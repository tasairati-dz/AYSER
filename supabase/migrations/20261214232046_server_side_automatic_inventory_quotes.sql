create unique index if not exists quote_offers_one_auto_per_merchant_request
on public.quote_offers(request_id,merchant_id)
where is_auto=true;

create or replace function private.auto_quote_request_from_inventory()
returns trigger
language plpgsql
security definer
set search_path=public,private,pg_temp
as $$
declare
  v_merchant record;
  v_request_item jsonb;
  v_inventory record;
  v_name text;
  v_qty_text text;
  v_qty numeric;
  v_line_total numeric;
  v_items_total numeric;
  v_delivery_fee numeric;
  v_custom_fee numeric;
  v_matched_count integer;
  v_priced_items jsonb;
  v_settings jsonb;
begin
  if new.status <> 'open'
     or coalesce(new.title,'') like '[عرض سريع]%'
     or coalesce(new.title,'') like '[بيع مباشر]%'
     or jsonb_typeof(new.items) <> 'array'
     or jsonb_array_length(new.items)=0 then
    return new;
  end if;

  for v_merchant in
    select p.id,p.wilaya,p.category,coalesce(p.delivery_settings,'{}'::jsonb) as settings
    from public.profiles p
    where p.role='merchant'
      and p.wilaya=new.wilaya
      and (p.category is null or p.category=new.category)
      and coalesce((p.delivery_settings->>'auto_respond_enabled')::boolean,true)
  loop
    if exists(
      select 1 from public.quote_offers o
      where o.request_id=new.id and o.merchant_id=v_merchant.id
    ) then
      continue;
    end if;

    v_items_total:=0;
    v_matched_count:=0;
    v_priced_items:='[]'::jsonb;

    for v_request_item in select value from jsonb_array_elements(new.items)
    loop
      v_name:=nullif(trim(v_request_item->>'name'),'');
      v_qty_text:=regexp_replace(coalesce(v_request_item->>'qty','1'),'[^0-9.]','','g');
      v_qty:=case when coalesce(v_qty_text,'')='' then 1 else greatest(v_qty_text::numeric,0.01) end;
      v_inventory:=null;

      if v_name is not null then
        select i.id,i.item_name,i.unit_price,i.cost_price,i.stock_qty
        into v_inventory
        from public.merchant_inventory i
        where i.merchant_id=v_merchant.id
          and i.unit_price>0
          and (
            lower(trim(i.item_name))=lower(v_name)
            or lower(i.item_name) like '%'||lower(v_name)||'%'
            or lower(v_name) like '%'||lower(i.item_name)||'%'
          )
        order by
          case when lower(trim(i.item_name))=lower(v_name) then 0 else 1 end,
          length(i.item_name)
        limit 1;
      end if;

      if v_inventory.id is not null then
        v_line_total:=round(v_inventory.unit_price*v_qty,2);
        v_items_total:=v_items_total+v_line_total;
        v_matched_count:=v_matched_count+1;
        v_priced_items:=v_priced_items||jsonb_build_array(jsonb_build_object(
          'name',coalesce(v_name,v_inventory.item_name),
          'qty',coalesce(v_request_item->>'qty','1'),
          'price',v_line_total,
          'cost_price',coalesce(v_inventory.cost_price,0),
          'available',true
        ));
      else
        v_priced_items:=v_priced_items||jsonb_build_array(jsonb_build_object(
          'name',coalesce(v_name,'سلعة'),
          'qty',coalesce(v_request_item->>'qty','1'),
          'price',0,
          'cost_price',0,
          'available',false
        ));
      end if;
    end loop;

    if v_matched_count=0 then
      continue;
    end if;

    v_settings:=v_merchant.settings;
    v_custom_fee:=nullif(v_settings->'wilaya_fees'->>new.wilaya,'')::numeric;
    if new.delivery_type='pickup' then
      v_delivery_fee:=0;
    elsif v_custom_fee is not null then
      v_delivery_fee:=v_custom_fee;
    elsif new.wilaya=v_merchant.wilaya then
      v_delivery_fee:=coalesce(nullif(v_settings->>'local_fee','')::numeric,0);
    elsif new.delivery_type='stopdesk' then
      v_delivery_fee:=coalesce(nullif(v_settings->>'stopdesk_fee','')::numeric,0);
    else
      v_delivery_fee:=coalesce(nullif(v_settings->>'national_home_fee','')::numeric,0);
    end if;

    insert into public.quote_offers(
      request_id,merchant_id,total_price,delivery_fee,priced_items,status,is_auto,price,notes
    ) values (
      new.id,v_merchant.id,v_items_total+v_delivery_fee,v_delivery_fee,v_priced_items,
      'pending',true,v_items_total,'تسعير آلي حسب مخزون التاجر'
    )
    on conflict (request_id,merchant_id) where is_auto=true do nothing;
  end loop;

  return new;
end;
$$;

revoke all on function private.auto_quote_request_from_inventory() from public,anon,authenticated;
drop trigger if exists a_auto_quote_request_inventory on public.quote_requests;
create trigger a_auto_quote_request_inventory
after insert on public.quote_requests
for each row execute function private.auto_quote_request_from_inventory();
