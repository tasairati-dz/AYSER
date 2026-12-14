-- Keep privileged chat RPC implementations outside the exposed public schema.
create schema if not exists private;
revoke all on schema private from public, anon;
grant usage on schema private to authenticated;

alter function public.open_order_conversation(uuid,uuid) set schema private;
alter function public.mark_chat_messages_read(uuid) set schema private;

revoke all on function private.open_order_conversation(uuid,uuid) from public, anon;
revoke all on function private.mark_chat_messages_read(uuid) from public, anon;
grant execute on function private.open_order_conversation(uuid,uuid) to authenticated;
grant execute on function private.mark_chat_messages_read(uuid) to authenticated;

create or replace function public.open_order_conversation(p_request_id uuid, p_merchant_id uuid)
returns uuid
language sql
security invoker
set search_path = public, private, pg_temp
as $$
  select private.open_order_conversation(p_request_id, p_merchant_id);
$$;
revoke all on function public.open_order_conversation(uuid,uuid) from public, anon;
grant execute on function public.open_order_conversation(uuid,uuid) to authenticated;

create or replace function public.mark_chat_messages_read(p_conversation_id uuid)
returns integer
language sql
security invoker
set search_path = public, private, pg_temp
as $$
  select private.mark_chat_messages_read(p_conversation_id);
$$;
revoke all on function public.mark_chat_messages_read(uuid) from public, anon;
grant execute on function public.mark_chat_messages_read(uuid) to authenticated;

revoke all on function public.touch_chat_conversation() from public, anon, authenticated;
