create or replace function public.search_inventory_item_names(
  p_query text,
  p_wilaya text default null,
  p_category text default null
)
returns table(item_name text)
language sql
stable
security invoker
set search_path=pg_catalog,public
as $$
  select distinct btrim(mi.item_name) as item_name
  from public.merchant_public_inventory mi
  join public.merchant_public_profiles p on p.id=mi.merchant_id
  where auth.uid() is not null
    and p.wilaya is not null
    and (p_wilaya is null or p.wilaya=p_wilaya)
    and (p_category is null or p.category is null or p.category=p_category)
    and nullif(btrim(p_query),'') is not null
    and public.normalize_arabic(mi.item_name)
        like public.normalize_arabic(btrim(p_query)) || '%'
  order by item_name
  limit 10;
$$;

create or replace function public.search_product_suggestions(
  p_query text,
  p_wilaya text,
  p_category text default null
)
returns table(item_name text,merchant_count bigint,min_price numeric)
language sql
stable
security invoker
set search_path=''
as $$
  select
    mi.item_name,
    count(distinct mi.merchant_id)::bigint,
    min(mi.unit_price)::numeric
  from public.merchant_public_inventory mi
  join public.merchant_public_profiles p on p.id=mi.merchant_id
  where auth.uid() is not null
    and p.role='merchant'
    and p.wilaya=p_wilaya
    and (p_category is null or p.category is null or p.category=p_category)
    and nullif(btrim(p_query),'') is not null
    and length(btrim(p_query))<=80
    and mi.item_name ilike '%'||btrim(p_query)||'%'
  group by mi.item_name
  order by count(distinct mi.merchant_id) desc,min(mi.unit_price) asc
  limit 8;
$$;

revoke all on function public.search_inventory_item_names(text,text,text) from public,anon;
revoke all on function public.search_product_suggestions(text,text,text) from public,anon;
grant execute on function public.search_inventory_item_names(text,text,text) to authenticated;
grant execute on function public.search_product_suggestions(text,text,text) to authenticated;
