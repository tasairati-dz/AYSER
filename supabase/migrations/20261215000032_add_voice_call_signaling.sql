create table if not exists public.voice_calls (
  id uuid primary key default gen_random_uuid(),
  conversation_id uuid not null references public.chat_conversations(id) on delete cascade,
  caller_id uuid not null references public.profiles(id) on delete cascade,
  callee_id uuid not null references public.profiles(id) on delete cascade,
  status text not null default 'ringing'
    check (status in ('ringing','accepted','rejected','ended','missed','failed')),
  offer jsonb not null,
  answer jsonb,
  created_at timestamptz not null default now(),
  accepted_at timestamptz,
  ended_at timestamptz,
  updated_at timestamptz not null default now(),
  constraint voice_calls_distinct_participants check (caller_id <> callee_id)
);

create table if not exists public.voice_call_signals (
  id uuid primary key default gen_random_uuid(),
  call_id uuid not null references public.voice_calls(id) on delete cascade,
  sender_id uuid not null references public.profiles(id) on delete cascade,
  signal_type text not null check (signal_type = 'ice-candidate'),
  payload jsonb not null,
  created_at timestamptz not null default now()
);

create index if not exists voice_calls_callee_status_created_idx
  on public.voice_calls (callee_id, status, created_at desc);
create index if not exists voice_calls_caller_created_idx
  on public.voice_calls (caller_id, created_at desc);
create index if not exists voice_call_signals_call_created_idx
  on public.voice_call_signals (call_id, created_at);

alter table public.voice_calls enable row level security;
alter table public.voice_call_signals enable row level security;

revoke all on public.voice_calls from anon;
revoke all on public.voice_call_signals from anon;
grant select, insert, update on public.voice_calls to authenticated;
grant select, insert on public.voice_call_signals to authenticated;

drop policy if exists "Chat participants read voice calls" on public.voice_calls;
create policy "Chat participants read voice calls"
on public.voice_calls for select to authenticated
using (
  exists (
    select 1 from public.chat_conversations c
    where c.id = voice_calls.conversation_id
      and auth.uid() in (c.customer_id, c.merchant_id)
      and auth.uid() in (voice_calls.caller_id, voice_calls.callee_id)
  )
);

drop policy if exists "Conversation participant starts voice calls" on public.voice_calls;
create policy "Conversation participant starts voice calls"
on public.voice_calls for insert to authenticated
with check (
  caller_id = (select auth.uid())
  and exists (
    select 1 from public.chat_conversations c
    where c.id = voice_calls.conversation_id
      and (
        (c.customer_id = voice_calls.caller_id and c.merchant_id = voice_calls.callee_id)
        or
        (c.merchant_id = voice_calls.caller_id and c.customer_id = voice_calls.callee_id)
      )
  )
);

drop policy if exists "Voice call participants update calls" on public.voice_calls;
create policy "Voice call participants update calls"
on public.voice_calls for update to authenticated
using (
  auth.uid() in (caller_id, callee_id)
  and exists (
    select 1 from public.chat_conversations c
    where c.id = voice_calls.conversation_id
      and auth.uid() in (c.customer_id, c.merchant_id)
  )
)
with check (
  auth.uid() in (caller_id, callee_id)
  and exists (
    select 1 from public.chat_conversations c
    where c.id = voice_calls.conversation_id
      and (
        (c.customer_id = voice_calls.caller_id and c.merchant_id = voice_calls.callee_id)
        or
        (c.merchant_id = voice_calls.caller_id and c.customer_id = voice_calls.callee_id)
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
      and auth.uid() in (v.caller_id, v.callee_id)
  )
);

drop policy if exists "Participants send own voice call signals" on public.voice_call_signals;
create policy "Participants send own voice call signals"
on public.voice_call_signals for insert to authenticated
with check (
  sender_id = (select auth.uid())
  and exists (
    select 1 from public.voice_calls v
    where v.id = voice_call_signals.call_id
      and auth.uid() in (v.caller_id, v.callee_id)
  )
);

do $$
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    begin
      alter publication supabase_realtime add table public.voice_calls;
    exception when duplicate_object then null;
    end;
    begin
      alter publication supabase_realtime add table public.voice_call_signals;
    exception when duplicate_object then null;
    end;
  end if;
end
$$;
