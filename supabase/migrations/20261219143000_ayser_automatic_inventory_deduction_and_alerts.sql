-- AYSER inventory automation: atomic stock deduction and threshold notifications.
-- Apply only in a tested non-production Supabase environment first.

-- Reuse the existing min_stock column rather than creating a parallel threshold field.
update public.merchant_inventory set min_stock = greatest(coalesce(min_stock, 5), 0) where min_stock is null or min_stock < 0;
alter table public.merchant_inventory alter column min_stock set default 5;
alter table public.merchant_inventory alter column min_stock set not null;
alter table public.merchant_inventory drop constraint if exists merchant_inventory_min_stock_nonnegative;
alter table public.merchant_inventory add constraint merchant_inventory_min_stock_nonnegative check (min_stock >= 0);

-- Emit one in-app notification when stock crosses the configured low threshold,
-- and another when it reaches zero. Replenishment does not emit alerts.
create or replace function public.notify_merchant_inventory_level()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public, pg_temp
as $$
declare
  v_title text;
  v_body text;
  v_type text;
begin
  if tg_op = 'UPDATE' and new.stock_qty is not distinct from old.stock_qty
     and new.min_stock is not distinct from old.min_stock then
    return new;
  end if;

  if coalesce(new.stock_qty, 0) = 0
     and (tg_op = 'INSERT' or coalesce(old.stock_qty, 0) > 0) then
    v_title := 'نفد المخزون';
    v_body := 'نفدت كمية المنتج: ' || coalesce(new.item_name, 'منتج');
    v_type := 'inventory_out_of_stock';
  elsif coalesce(new.stock_qty, 0) > 0
    and coalesce(new.stock_qty, 0) <= coalesce(new.min_stock, 5)
    and (tg_op = 'INSERT'
      or coalesce(old.stock_qty, 0) > coalesce(old.min_stock, 5)
      or old.min_stock is distinct from new.min_stock) then
    v_title := 'المخزون منخفض';
    v_body := 'بقيت ' || new.stock_qty::text || ' من المنتج: ' || coalesce(new.item_name, 'منتج');
    v_type := 'inventory_low_stock';
  else
    return new;
  end if;

  insert into public.app_notifications(user_id, notif_type, title, body, data)
  values (
    new.merchant_id,
    v_type,
    v_title,
    v_body,
    jsonb_build_object(
      'tab', 'inventory',
      'inventory_id', new.id,
      'stock_qty', new.stock_qty,
      'min_stock', new.min_stock
    )
  );

  return new;
end;
$$;

drop trigger if exists trg_notify_merchant_inventory_level on public.merchant_inventory;
create trigger trg_notify_merchant_inventory_level
after insert or update of stock_qty, min_stock on public.merchant_inventory
for each row execute function public.notify_merchant_inventory_level();

-- Deduct inventory for normal orders at the moment delivery is confirmed.
-- The trigger executes in the same transaction as the order status change;
-- insufficient stock aborts delivery confirmation and prevents overselling.
create or replace function public.deduct_inventory_for_delivered_order()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_merchant_id uuid;
  v_items jsonb;
  v_item jsonb;
  v_name text;
  v_qty numeric;
  v_inventory_id uuid;
  v_stock integer;
begin
  if new.status <> 'delivered' or old.status = 'delivered'
     or coalesce(new.title, '') like '[بيع مباشر]%' then
    return new;
  end if;

  -- Idempotency guard for a delivery transaction already committed by this RPC.
  if exists (
    select 1 from public.merchant_transactions t
    where t.request_id = new.id
      and t.transaction_type = 'order_delivery'
      and t.metadata->>'source' = 'delivery_confirmation'
  ) then
    return new;
  end if;

  select o.merchant_id,
         case when jsonb_typeof(o.priced_items) = 'array' and jsonb_array_length(o.priced_items) > 0
              then o.priced_items else coalesce(new.items, '[]'::jsonb) end
    into v_merchant_id, v_items
  from public.quote_offers o
  where o.request_id = new.id
    and o.status in ('accepted', 'selected')
    and (new.accepted_merchant_id is null or o.merchant_id::text = new.accepted_merchant_id
         or o.id::text = new.accepted_offer_id)
  order by case when o.id::text = new.accepted_offer_id then 0
                when o.merchant_id::text = new.accepted_merchant_id then 1 else 2 end,
           coalesce(o.accepted_at, o.created_at) desc
  limit 1;

  if v_merchant_id is null or jsonb_typeof(v_items) <> 'array' then
    return new;
  end if;

  for v_item in select value from jsonb_array_elements(v_items)
  loop
    v_name := nullif(trim(coalesce(v_item->>'name', v_item->>'item_name', '')), '');
    v_qty := coalesce(
      nullif(regexp_replace(coalesce(v_item->>'qty', '1'), '[^0-9.]', '', 'g'), '')::numeric,
      1
    );

    if v_name is null then
      continue;
    end if;

    if v_qty <= 0 or v_qty <> trunc(v_qty) then
      raise exception 'Invalid inventory quantity for item %', v_name;
    end if;

    select id, stock_qty
      into v_inventory_id, v_stock
    from public.merchant_inventory
    where merchant_id = v_merchant_id
      and lower(trim(item_name)) = lower(trim(v_name))
    order by id
    limit 1
    for update;

    -- Items not registered in the merchant inventory remain valid free-text items.
    if v_inventory_id is null then
      continue;
    end if;

    if coalesce(v_stock, 0) < v_qty then
      raise exception 'Insufficient stock for %: available %, requested %',
        v_name, coalesce(v_stock, 0), v_qty;
    end if;

    update public.merchant_inventory
       set stock_qty = stock_qty - v_qty::integer
     where id = v_inventory_id and merchant_id = v_merchant_id;
  end loop;

  return new;
end;
$$;

drop trigger if exists trg_deduct_inventory_for_delivered_order on public.quote_requests;
create trigger trg_deduct_inventory_for_delivered_order
before update of status on public.quote_requests
for each row execute function public.deduct_inventory_for_delivered_order();

-- Tighten direct-sale RPC: linked inventory must have enough stock and
-- fractional quantities cannot silently bypass stock deduction.
create or replace function private.register_direct_sale_impl(
  p_item_name text,p_qty numeric,p_unit_sell numeric,p_unit_cost numeric,
  p_customer_label text default 'زبون المحل (بيع مباشر)',p_inventory_id uuid default null
)
returns table(request_id uuid,offer_id uuid,transaction_id uuid,amount numeric)
language plpgsql security definer
set search_path=public,private,pg_temp
as $$
declare
  v_uid uuid:=auth.uid();
  v_profile record;
  v_inventory_id uuid;
  v_inventory_cost numeric:=0;
  v_stock integer:=0;
  v_qty numeric;
  v_total numeric;
  v_cost_total numeric;
  v_item jsonb;
  v_request_id uuid;
  v_offer_id uuid;
  v_transaction_id uuid;
  v_unit_cost numeric;
begin
  if v_uid is null then raise exception 'Authentication required'; end if;
  select id,role,full_name,shop_name,category,wilaya into v_profile
  from public.profiles where id=v_uid;
  if v_profile.id is null or v_profile.role<>'merchant' then raise exception 'Only merchants can register direct sales'; end if;

  v_qty:=coalesce(p_qty,0);
  if nullif(trim(p_item_name),'') is null or v_qty<=0 or coalesce(p_unit_sell,0)<=0 or coalesce(p_unit_cost,0)<0 then
    raise exception 'Invalid item, quantity, or price';
  end if;

  if p_inventory_id is not null then
    if v_qty <> trunc(v_qty) then raise exception 'Inventory quantity must be a whole number'; end if;
    select id,cost_price,stock_qty into v_inventory_id,v_inventory_cost,v_stock
    from public.merchant_inventory
    where id=p_inventory_id and merchant_id=v_uid
    for update;
    if v_inventory_id is null then raise exception 'Inventory item not found for this merchant'; end if;
    if coalesce(v_stock,0) < v_qty then
      raise exception 'Insufficient stock: available %, requested %', coalesce(v_stock,0), v_qty;
    end if;
  end if;

  v_unit_cost:=case when coalesce(p_unit_cost,0)>0 then p_unit_cost else coalesce(v_inventory_cost,0) end;
  v_total:=round(v_qty*p_unit_sell,2);
  v_cost_total:=round(v_qty*v_unit_cost,2);
  v_item:=jsonb_build_object(
    'name',trim(p_item_name),'qty',v_qty::text,'price',v_total,
    'unit_price',p_unit_sell,'cost_price',v_unit_cost,'available',true
  );

  insert into public.quote_requests(
    customer_id,category,wilaya,municipality,title,items,delivery_type,status
  ) values (
    v_uid,coalesce(v_profile.category,'supermarket'),v_profile.wilaya,
    coalesce(nullif(trim(p_customer_label),''),'زبون المحل (بيع مباشر)'),
    '[بيع مباشر] '||trim(p_item_name)||' ('||v_qty::text||')',
    jsonb_build_array(v_item),'pickup','delivered'
  ) returning id into v_request_id;

  insert into public.quote_offers(
    request_id,merchant_id,total_price,delivery_fee,priced_items,status,price
  ) values (
    v_request_id,v_uid,v_total,0,jsonb_build_array(v_item),'accepted',v_total
  ) returning id into v_offer_id;

  insert into public.merchant_transactions(
    merchant_id,request_id,offer_id,transaction_type,amount,delivery_fee,cost_amount,profit_amount,cost_known,transaction_at,metadata
  ) values (
    v_uid,v_request_id,v_offer_id,'direct_sale',v_total,0,v_cost_total,v_total-v_cost_total,v_unit_cost>0,now(),
    jsonb_build_object('title','[بيع مباشر] '||trim(p_item_name),'items',jsonb_build_array(v_item),'source','direct_sale_rpc')
  ) returning id into v_transaction_id;

  if p_inventory_id is not null then
    update public.merchant_inventory
       set stock_qty = stock_qty - v_qty::integer
     where id=p_inventory_id and merchant_id=v_uid;
  end if;

  return query select v_request_id,v_offer_id,v_transaction_id,v_total;
end;
$$;

revoke all on function private.register_direct_sale_impl(text,numeric,numeric,numeric,text,uuid) from public,anon;
grant execute on function private.register_direct_sale_impl(text,numeric,numeric,numeric,text,uuid) to authenticated;

-- The legacy auto-responder trigger previously ran for every inserted request,
-- including direct sales created with status='delivered'. Restrict it to genuine
-- open customer requests so a direct sale cannot create unrelated pending offers.
drop trigger if exists trg_auto_respond_inventory on public.quote_requests;
create trigger trg_auto_respond_inventory
after insert on public.quote_requests
for each row
when (new.status = 'open' and coalesce(new.title, '') not like '[بيع مباشر]%')
execute function public.auto_respond_from_inventory();
