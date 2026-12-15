create index if not exists voice_calls_conversation_idx
  on public.voice_calls (conversation_id);
create index if not exists voice_call_signals_sender_idx
  on public.voice_call_signals (sender_id);

drop policy if exists "Chat participants read voice calls" on public.voice_calls;
create policy "Chat participants read voice calls"
on public.voice_calls for select to authenticated
using (
  exists (
    select 1 from public.chat_conversations c
    where c.id = voice_calls.conversation_id
      and (select auth.uid()) in (c.customer_id, c.merchant_id)
      and (select auth.uid()) in (voice_calls.caller_id, voice_calls.callee_id)
  )
);

drop policy if exists "Voice call participants update calls" on public.voice_calls;
create policy "Voice call participants update calls"
on public.voice_calls for update to authenticated
using (
  (select auth.uid()) in (caller_id, callee_id)
  and exists (
    select 1 from public.chat_conversations c
    where c.id = voice_calls.conversation_id
      and (select auth.uid()) in (c.customer_id, c.merchant_id)
  )
)
with check (
  (select auth.uid()) in (caller_id, callee_id)
  and exists (
    select 1 from public.chat_conversations c
    where c.id = voice_calls.conversation_id
      and (
        (c.customer_id = voice_calls.caller_id and c.merchant_id = voice_calls.callee_id)
        or (c.merchant_id = voice_calls.caller_id and c.customer_id = voice_calls.callee_id)
      )
  )
);

drop policy if exists "Voice call participants read signals" on public.voice_call_signals;
create policy "Voice call participants read signals"
on public.voice_call_signals for select to authenticated
using (
  exists (
    select 1 from public.voice_calls v
    where v.id = voice_call_signals.call_id
      and (select auth.uid()) in (v.caller_id, v.callee_id)
  )
);
