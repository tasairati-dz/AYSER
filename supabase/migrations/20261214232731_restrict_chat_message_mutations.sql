drop policy if exists "Recipients mark messages read" on public.chat_messages;
revoke update on public.chat_messages from anon,authenticated;

drop policy if exists "Participants send own chat messages" on public.chat_messages;
create policy "Participants send own chat messages" on public.chat_messages
for insert to authenticated
with check (
  sender_id=(select auth.uid())
  and message_type in ('text','image','video','audio')
  and exists(
    select 1 from public.chat_conversations c
    where c.id=chat_messages.conversation_id
      and (c.customer_id=(select auth.uid()) or c.merchant_id=(select auth.uid()))
  )
);
