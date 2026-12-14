-- Include legacy direct-sale requests even when their old offer status was not accepted.
insert into public.merchant_transactions(
  merchant_id,request_id,offer_id,transaction_type,amount,delivery_fee,cost_amount,profit_amount,transaction_at,metadata
)
select
  q.customer_id,
  q.id,
  o.id,
  'direct_sale',
  greatest(coalesce((
    select sum(coalesce(nullif(i->>'price','')::numeric,0))
    from jsonb_array_elements(
      case
        when jsonb_typeof(o.priced_items)='array' and jsonb_array_length(o.priced_items)>0 then o.priced_items
        when jsonb_typeof(q.items)='array' then q.items
        else '[]'::jsonb
      end
    ) i
  ),coalesce(o.total_price,o.price,0)),0),
  0,
  coalesce((
    select sum(
      coalesce(nullif(i->>'cost_price','')::numeric,0) *
      coalesce(nullif(regexp_replace(coalesce(i->>'qty','1'),'[^0-9.]','','g'),'')::numeric,1)
    )
    from jsonb_array_elements(
      case
        when jsonb_typeof(o.priced_items)='array' and jsonb_array_length(o.priced_items)>0 then o.priced_items
        when jsonb_typeof(q.items)='array' then q.items
        else '[]'::jsonb
      end
    ) i
  ),0),
  greatest(coalesce((
    select sum(coalesce(nullif(i->>'price','')::numeric,0))
    from jsonb_array_elements(
      case
        when jsonb_typeof(o.priced_items)='array' and jsonb_array_length(o.priced_items)>0 then o.priced_items
        when jsonb_typeof(q.items)='array' then q.items
        else '[]'::jsonb
      end
    ) i
  ),coalesce(o.total_price,o.price,0)),0)
  - coalesce((
    select sum(
      coalesce(nullif(i->>'cost_price','')::numeric,0) *
      coalesce(nullif(regexp_replace(coalesce(i->>'qty','1'),'[^0-9.]','','g'),'')::numeric,1)
    )
    from jsonb_array_elements(
      case
        when jsonb_typeof(o.priced_items)='array' and jsonb_array_length(o.priced_items)>0 then o.priced_items
        when jsonb_typeof(q.items)='array' then q.items
        else '[]'::jsonb
      end
    ) i
  ),0),
  coalesce(q.created_at,now()),
  jsonb_build_object('title',q.title,'items',coalesce(o.priced_items,q.items,'[]'::jsonb),'source','legacy_direct_sale_backfill')
from public.quote_requests q
join public.profiles p on p.id=q.customer_id and p.role='merchant'
left join lateral (
  select o1.id,o1.priced_items,o1.total_price,o1.price
  from public.quote_offers o1
  where o1.request_id=q.id and o1.merchant_id=q.customer_id
  order by case when o1.status in ('accepted','selected') then 0 else 1 end, o1.created_at desc
  limit 1
) o on true
where q.status='delivered' and q.title like '[بيع مباشر]%'
on conflict (request_id) do nothing;
