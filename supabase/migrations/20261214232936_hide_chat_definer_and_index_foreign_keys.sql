create or replace function private.get_or_create_chat_conversation(
  p_quote_request_id uuid,
  p_merchant_id uuid
)
returns uuid
language plpgsql
security definer
set search_path=public,private,pg_temp
as $$
declare
  v_uid uuid:=auth.uid();
  v_request record;
  v_customer_id uuid;
  v_merchant_id uuid;
  v_customer record;
  v_merchant record;
  v_conversation_id uuid;
begin
  if v_uid is null then raise exception 'Authentication required'; end if;
  if p_quote_request_id is null or p_merchant_id is null then raise exception 'Request and merchant are required'; end if;

  select q.id,q.customer_id,q.status into v_request
  from public.quote_requests q where q.id=p_quote_request_id;
  if not found or v_request.status='cancelled' then raise exception 'Request not available for chat'; end if;

  if v_request.customer_id=v_uid then
    v_customer_id:=v_uid; v_merchant_id:=p_merchant_id;
  elsif p_merchant_id=v_uid then
    v_customer_id:=v_request.customer_id; v_merchant_id:=v_uid;
  else
    raise exception 'You are not a participant in this request';
  end if;
  if v_customer_id=v_merchant_id then raise exception 'Self-chat is not allowed'; end if;

  select p.id,p.full_name,p.avatar_url,p.role into v_customer
  from public.profiles p where p.id=v_customer_id and p.role='customer';
  if not found then raise exception 'Customer profile not found'; end if;

  select p.id,coalesce(p.shop_name,p.full_name) as display_name,p.avatar_url,p.role into v_merchant
  from public.profiles p where p.id=v_merchant_id and p.role='merchant';
  if not found then raise exception 'Merchant profile not found'; end if;

  if not exists (
    select 1 from public.quote_offers o
    where o.request_id=p_quote_request_id and o.merchant_id=v_merchant_id
      and o.status in ('pending','accepted','selected')
  ) then raise exception 'A valid offer from this merchant is required before chat'; end if;

  insert into public.chat_conversations(
    quote_request_id,customer_id,merchant_id,
    customer_name,customer_avatar_url,merchant_name,merchant_avatar_url
  ) values (
    p_quote_request_id,v_customer_id,v_merchant_id,
    v_customer.full_name,v_customer.avatar_url,
    v_merchant.display_name,v_merchant.avatar_url
  )
  on conflict (quote_request_id,customer_id,merchant_id)
  do update set
    customer_name=excluded.customer_name,
    customer_avatar_url=excluded.customer_avatar_url,
    merchant_name=excluded.merchant_name,
    merchant_avatar_url=excluded.merchant_avatar_url,
    updated_at=now()
  returning id into v_conversation_id;
  return v_conversation_id;
end;
$$;

revoke all on function private.get_or_create_chat_conversation(uuid,uuid) from public,anon;
grant usage on schema private to authenticated;
grant execute on function private.get_or_create_chat_conversation(uuid,uuid) to authenticated;

create or replace function public.get_or_create_chat_conversation(
  p_quote_request_id uuid,
  p_merchant_id uuid
)
returns uuid
language sql
security invoker
set search_path=''
as $$
  select private.get_or_create_chat_conversation(p_quote_request_id,p_merchant_id);
$$;

revoke all on function public.get_or_create_chat_conversation(uuid,uuid) from public,anon;
grant execute on function public.get_or_create_chat_conversation(uuid,uuid) to authenticated;

create index if not exists chat_messages_sender_id_idx
on public.chat_messages(sender_id);

create index if not exists merchant_transactions_offer_id_idx
on public.merchant_transactions(offer_id);
