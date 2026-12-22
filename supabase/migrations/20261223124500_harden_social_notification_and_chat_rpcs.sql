-- Keep trigger-only notification code out of the public RPC surface.
revoke all on function public.notify_social_event() from public, anon, authenticated;

-- Keep the privileged direct-chat implementation in the non-exposed private schema.
create or replace function private.get_or_create_direct_chat_conversation(p_peer_id uuid)
returns uuid
language plpgsql
security definer
set search_path = public, private, pg_temp
as $$
declare
  v_uid uuid := auth.uid();
  v_me record;
  v_peer record;
  v_customer_id uuid;
  v_merchant_id uuid;
  v_customer_name text;
  v_customer_avatar text;
  v_merchant_name text;
  v_merchant_avatar text;
  v_id uuid;
begin
  if v_uid is null then raise exception 'Authentication required'; end if;
  if p_peer_id is null or p_peer_id = v_uid then raise exception 'Invalid chat participant'; end if;

  select id, role, coalesce(nullif(trim(full_name),''),nullif(trim(name),''),'مستخدم') as display_name,
         coalesce(nullif(trim(shop_name),''),nullif(trim(full_name),''),'متجر') as shop_display,
         avatar_url into v_me from public.profiles where id = v_uid;
  if not found then raise exception 'Your profile was not found'; end if;
  select id, role, coalesce(nullif(trim(full_name),''),nullif(trim(name),''),'مستخدم') as display_name,
         coalesce(nullif(trim(shop_name),''),nullif(trim(full_name),''),'متجر') as shop_display,
         avatar_url into v_peer from public.profiles where id = p_peer_id;
  if not found then raise exception 'Profile not found'; end if;

  if exists (
    select 1 from public.chat_user_blocks b
    where (b.blocker_id = v_uid and b.blocked_id = p_peer_id)
       or (b.blocker_id = p_peer_id and b.blocked_id = v_uid)
  ) then raise exception 'Chat is unavailable because one account has blocked the other'; end if;

  if v_me.role = 'customer' and v_peer.role = 'merchant' then
    v_customer_id := v_uid; v_merchant_id := p_peer_id;
    v_customer_name := v_me.display_name; v_customer_avatar := v_me.avatar_url;
    v_merchant_name := v_peer.shop_display; v_merchant_avatar := v_peer.avatar_url;
  elsif v_me.role = 'merchant' and v_peer.role = 'customer' then
    v_customer_id := p_peer_id; v_merchant_id := v_uid;
    v_customer_name := v_peer.display_name; v_customer_avatar := v_peer.avatar_url;
    v_merchant_name := v_me.shop_display; v_merchant_avatar := v_me.avatar_url;
  else
    raise exception 'Direct chat is available between customer and merchant accounts';
  end if;

  insert into public.chat_conversations(
    quote_request_id, customer_id, merchant_id,
    customer_name, customer_avatar_url, merchant_name, merchant_avatar_url
  ) values (
    null, v_customer_id, v_merchant_id,
    v_customer_name, v_customer_avatar, v_merchant_name, v_merchant_avatar
  )
  on conflict (customer_id, merchant_id) where quote_request_id is null
  do update set
    customer_name = excluded.customer_name,
    customer_avatar_url = excluded.customer_avatar_url,
    merchant_name = excluded.merchant_name,
    merchant_avatar_url = excluded.merchant_avatar_url,
    updated_at = now()
  returning id into v_id;
  return v_id;
end;
$$;

revoke all on function private.get_or_create_direct_chat_conversation(uuid) from public, anon, authenticated;
grant usage on schema private to authenticated;
grant execute on function private.get_or_create_direct_chat_conversation(uuid) to authenticated;

drop function if exists public.get_or_create_direct_chat_conversation(uuid);
create function public.get_or_create_direct_chat_conversation(p_peer_id uuid)
returns uuid
language sql
security invoker
set search_path = public, private, pg_temp
as $$
  select private.get_or_create_direct_chat_conversation(p_peer_id);
$$;
revoke all on function public.get_or_create_direct_chat_conversation(uuid) from public, anon;
grant execute on function public.get_or_create_direct_chat_conversation(uuid) to authenticated;
