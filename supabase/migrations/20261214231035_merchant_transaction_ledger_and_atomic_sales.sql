-- Transaction ledger and atomic merchant actions.
create table if not exists public.merchant_transactions (
  id uuid primary key default gen_random_uuid(),
  merchant_id uuid not null references public.profiles(id) on delete restrict,
  request_id uuid not null references public.quote_requests(id) on delete restrict,
  offer_id uuid references public.quote_offers(id) on delete set null,
  transaction_type text not null check (transaction_type in ('order_delivery','direct_sale')),
  amount numeric not null default 0 check (amount >= 0),
  delivery_fee numeric not null default 0 check (delivery_fee >= 0),
  cost_amount numeric not null default 0 check (cost_amount >= 0),
  profit_amount numeric not null default 0,
  transaction_at timestamptz not null default now(),
  metadata jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  constraint merchant_transactions_request_unique unique (request_id)
);
create index if not exists merchant_transactions_merchant_date_idx on public.merchant_transactions(merchant_id,transaction_at desc);
alter table public.merchant_transactions enable row level security;
drop policy if exists "Merchants read own transactions" on public.merchant_transactions;
create policy "Merchants read own transactions" on public.merchant_transactions
for select to authenticated using (merchant_id = (select auth.uid()));
revoke all on public.merchant_transactions from anon, authenticated;
grant select on public.merchant_transactions to authenticated;

with chosen as (
  select distinct on (q.id)
    q.id as request_id, o.id as offer_id, o.merchant_id,
    q.title, q.created_at, q.updated_at, o.priced_items, q.items,
    coalesce(o.delivery_fee,0) as delivery_fee,
    coalesce(o.total_price,o.price,0) as total_price
  from public.quote_requests q
  join public.quote_offers o on o.request_id=q.id
  where q.status='delivered' and o.status in ('accepted','selected')
  order by q.id,
    case when q.accepted_merchant_id=o.merchant_id::text then 0 else 1 end,
    coalesce(o.accepted_at,o.created_at) desc
), metrics as (
  select c.*,
    coalesce((
      select sum(coalesce(nullif(i->>'price','')::numeric,0))
      from jsonb_array_elements(case when jsonb_typeof(c.priced_items)='array' then c.priced_items else '[]'::jsonb end) i
    ),greatest(c.total_price-c.delivery_fee,0)) as sales_amount,
    coalesce((
      select sum(
        coalesce(nullif(i->>'cost_price','')::numeric,0) *
        coalesce(nullif(regexp_replace(coalesce(i->>'qty','1'),'[^0-9.]','','g'),'')::numeric,1)
      )
      from jsonb_array_elements(case when jsonb_typeof(c.priced_items)='array' then c.priced_items else '[]'::jsonb end) i
    ),0) as cost_amount
  from chosen c
)
insert into public.merchant_transactions(
  merchant_id,request_id,offer_id,transaction_type,amount,delivery_fee,cost_amount,profit_amount,transaction_at,metadata
)
select merchant_id,request_id,offer_id,
  case when coalesce(title,'') like '[بيع مباشر]%' then 'direct_sale' else 'order_delivery' end,
  greatest(sales_amount,0),delivery_fee,cost_amount,sales_amount-cost_amount,
  coalesce(updated_at,created_at,now()),
  jsonb_build_object('title',title,'items',coalesce(priced_items,items,'[]'::jsonb),'source','historical_backfill')
from metrics
on conflict (request_id) do nothing;

create or replace function private.mark_order_delivered_impl(p_request_id uuid)
returns jsonb language plpgsql security definer
set search_path=public,private,pg_temp
as $$
declare
  v_uid uuid:=auth.uid();
  v_offer record;
  v_request record;
  v_amount numeric;
  v_cost numeric;
  v_transaction_id uuid;
  v_items jsonb;
begin
  if v_uid is null then raise exception 'Authentication required'; end if;
  if not exists(select 1 from public.profiles p where p.id=v_uid and p.role='merchant') then
    raise exception 'Only merchants can confirm delivery';
  end if;

  select q.id,q.status,q.title,q.items,q.customer_id into v_request
  from public.quote_requests q where q.id=p_request_id;
  if v_request.id is null then raise exception 'Order not found'; end if;
  if v_request.status not in ('accepted','delivered') then
    raise exception 'Order must be accepted before delivery confirmation';
  end if;

  select o.id,o.total_price,o.price,o.delivery_fee,o.priced_items into v_offer
  from public.quote_offers o
  where o.request_id=p_request_id and o.merchant_id=v_uid and o.status in ('accepted','selected')
  order by coalesce(o.accepted_at,o.created_at) desc
  limit 1;
  if v_offer.id is null then raise exception 'No accepted offer belongs to this merchant'; end if;

  v_items := case when jsonb_typeof(v_offer.priced_items)='array' and jsonb_array_length(v_offer.priced_items)>0
                  then v_offer.priced_items else coalesce(v_request.items,'[]'::jsonb) end;

  select coalesce(sum(coalesce(nullif(i->>'price','')::numeric,0)),0),
         coalesce(sum(
           coalesce(nullif(i->>'cost_price','')::numeric,0) *
           coalesce(nullif(regexp_replace(coalesce(i->>'qty','1'),'[^0-9.]','','g'),'')::numeric,1)
         ),0)
    into v_amount,v_cost
  from jsonb_array_elements(case when jsonb_typeof(v_items)='array' then v_items else '[]'::jsonb end) i;

  if v_amount <= 0 then
    v_amount := greatest(coalesce(v_offer.total_price,v_offer.price,0)-coalesce(v_offer.delivery_fee,0),0);
  end if;

  update public.quote_requests
  set status='delivered', updated_at=now(),
      accepted_merchant_id=coalesce(accepted_merchant_id,v_uid::text),
      accepted_offer_id=coalesce(accepted_offer_id,v_offer.id::text),
      accepted_price=coalesce(accepted_price,coalesce(v_offer.total_price,v_offer.price,0)),
      accepted_at=coalesce(accepted_at,now())
  where id=p_request_id and status is distinct from 'delivered';

  insert into public.merchant_transactions(
    merchant_id,request_id,offer_id,transaction_type,amount,delivery_fee,cost_amount,profit_amount,transaction_at,metadata
  )
  values(
    v_uid,p_request_id,v_offer.id,
    case when coalesce(v_request.title,'') like '[بيع مباشر]%' then 'direct_sale' else 'order_delivery' end,
    greatest(v_amount,0),coalesce(v_offer.delivery_fee,0),greatest(v_cost,0),v_amount-v_cost,now(),
    jsonb_build_object('title',v_request.title,'items',v_items,'source','delivery_confirmation')
  )
  on conflict (request_id) do nothing
  returning id into v_transaction_id;

  if v_transaction_id is null then
    select id into v_transaction_id from public.merchant_transactions where request_id=p_request_id and merchant_id=v_uid;
    if v_transaction_id is null then raise exception 'This order already has a transaction for another merchant'; end if;
  end if;

  return jsonb_build_object('success',true,'request_id',p_request_id,'transaction_id',v_transaction_id,'amount',v_amount,'profit',v_amount-v_cost);
end;
$$;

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
    select id,cost_price,stock_qty into v_inventory_id,v_inventory_cost,v_stock
    from public.merchant_inventory
    where id=p_inventory_id and merchant_id=v_uid
    for update;
    if v_inventory_id is null then raise exception 'Inventory item not found for this merchant'; end if;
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
    merchant_id,request_id,offer_id,transaction_type,amount,delivery_fee,cost_amount,profit_amount,transaction_at,metadata
  ) values (
    v_uid,v_request_id,v_offer_id,'direct_sale',v_total,0,v_cost_total,v_total-v_cost_total,now(),
    jsonb_build_object('title','[بيع مباشر] '||trim(p_item_name),'items',jsonb_build_array(v_item),'source','direct_sale_rpc')
  ) returning id into v_transaction_id;

  if p_inventory_id is not null and v_qty=trunc(v_qty) and coalesce(v_stock,0)>0 then
    update public.merchant_inventory
    set stock_qty=greatest(0,coalesce(stock_qty,0)-v_qty::integer)
    where id=p_inventory_id and merchant_id=v_uid;
  end if;

  return query select v_request_id,v_offer_id,v_transaction_id,v_total;
end;
$$;

revoke all on function private.mark_order_delivered_impl(uuid) from public,anon;
revoke all on function private.register_direct_sale_impl(text,numeric,numeric,numeric,text,uuid) from public,anon;
grant execute on function private.mark_order_delivered_impl(uuid) to authenticated;
grant execute on function private.register_direct_sale_impl(text,numeric,numeric,numeric,text,uuid) to authenticated;

create or replace function public.merchant_mark_order_delivered(p_request_id uuid)
returns jsonb language sql security invoker
set search_path=public,private,pg_temp
as $$ select private.mark_order_delivered_impl(p_request_id); $$;
revoke all on function public.merchant_mark_order_delivered(uuid) from public,anon;
grant execute on function public.merchant_mark_order_delivered(uuid) to authenticated;

create or replace function public.merchant_register_direct_sale(
  p_item_name text,p_qty numeric,p_unit_sell numeric,p_unit_cost numeric,
  p_customer_label text default 'زبون المحل (بيع مباشر)',p_inventory_id uuid default null
)
returns table(request_id uuid,offer_id uuid,transaction_id uuid,amount numeric)
language sql security invoker
set search_path=public,private,pg_temp
as $$ select * from private.register_direct_sale_impl(p_item_name,p_qty,p_unit_sell,p_unit_cost,p_customer_label,p_inventory_id); $$;
revoke all on function public.merchant_register_direct_sale(text,numeric,numeric,numeric,text,uuid) from public,anon;
grant execute on function public.merchant_register_direct_sale(text,numeric,numeric,numeric,text,uuid) to authenticated;
