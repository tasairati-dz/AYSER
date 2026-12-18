-- Per-user chat inbox hiding, abuse reports, and mutual chat blocking.
-- This migration is staged for isolated testing; do not apply directly to production.

create table if not exists public.chat_conversation_hides (
  conversation_id uuid not null references public.chat_conversations(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (conversation_id, user_id)
);

create table if not exists public.chat_user_blocks (
  blocker_id uuid not null references public.profiles(id) on delete cascade,
  blocked_id uuid not null references public.profiles(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (blocker_id, blocked_id),
  constraint chat_user_blocks_no_self check (blocker_id <> blocked_id)
);

create table if not exists public.chat_reports (
  id uuid primary key default gen_random_uuid(),
  reporter_id uuid not null references public.profiles(id) on delete cascade,
  reported_user_id uuid not null references public.profiles(id) on delete cascade,
  conversation_id uuid not null references public.chat_conversations(id) on delete cascade,
  reason text not null check (length(trim(reason)) between 2 and 120),
  details text,
  status text not null default 'open' check (status in ('open','reviewing','resolved','dismissed')),
  created_at timestamptz not null default now(),
  constraint chat_reports_not_self check (reporter_id <> reported_user_id)
);

create index if not exists chat_user_blocks_reverse_idx
  on public.chat_user_blocks(blocked_id, blocker_id);
create index if not exists chat_reports_status_created_idx
  on public.chat_reports(status, created_at desc);

alter table public.chat_conversation_hides enable row level security;
alter table public.chat_user_blocks enable row level security;
alter table public.chat_reports enable row level security;

revoke all on public.chat_conversation_hides, public.chat_user_blocks, public.chat_reports from anon, authenticated;
grant select, insert, update, delete on public.chat_conversation_hides to authenticated;
grant select, insert, delete on public.chat_user_blocks to authenticated;
grant select, insert on public.chat_reports to authenticated;

drop policy if exists chat_hides_owner on public.chat_conversation_hides;
create policy chat_hides_owner on public.chat_conversation_hides
for all to authenticated
using (user_id = (select auth.uid()))
with check (
  user_id = (select auth.uid())
  and exists (
    select 1 from public.chat_conversations c
    where c.id = conversation_id
      and (c.customer_id = (select auth.uid()) or c.merchant_id = (select auth.uid()))
  )
);

drop policy if exists chat_blocks_participant_read on public.chat_user_blocks;
create policy chat_blocks_participant_read on public.chat_user_blocks
for select to authenticated
using (blocker_id = (select auth.uid()) or blocked_id = (select auth.uid()));

drop policy if exists chat_blocks_insert_self on public.chat_user_blocks;
create policy chat_blocks_insert_self on public.chat_user_blocks
for insert to authenticated
with check (
  blocker_id = (select auth.uid())
  and blocked_id <> (select auth.uid())
);

drop policy if exists chat_blocks_delete_self on public.chat_user_blocks;
create policy chat_blocks_delete_self on public.chat_user_blocks
for delete to authenticated
using (blocker_id = (select auth.uid()));

drop policy if exists chat_reports_insert_participant on public.chat_reports;
create policy chat_reports_insert_participant on public.chat_reports
for insert to authenticated
with check (
  reporter_id = (select auth.uid())
  and reported_user_id <> (select auth.uid())
  and exists (
    select 1 from public.chat_conversations c
    where c.id = conversation_id
      and (
        (c.customer_id = (select auth.uid()) and c.merchant_id = reported_user_id)
        or (c.merchant_id = (select auth.uid()) and c.customer_id = reported_user_id)
      )
  )
);

drop policy if exists chat_reports_read_own on public.chat_reports;
create policy chat_reports_read_own on public.chat_reports
for select to authenticated
using (reporter_id = (select auth.uid()));

-- Hide conversations from both participants while either direction of block exists.
drop policy if exists "Chat participants read conversations" on public.chat_conversations;
create policy "Chat participants read conversations" on public.chat_conversations
for select to authenticated
using (
  ((select auth.uid()) = customer_id or (select auth.uid()) = merchant_id)
  and not exists (
    select 1 from public.chat_user_blocks b
    where (b.blocker_id = customer_id and b.blocked_id = merchant_id)
       or (b.blocker_id = merchant_id and b.blocked_id = customer_id)
  )
);

drop policy if exists "Chat participants read messages" on public.chat_messages;
create policy "Chat participants read messages" on public.chat_messages
for select to authenticated
using (
  exists (
    select 1 from public.chat_conversations c
    where c.id = chat_messages.conversation_id
      and ((select auth.uid()) = c.customer_id or (select auth.uid()) = c.merchant_id)
      and not exists (
        select 1 from public.chat_user_blocks b
        where (b.blocker_id = c.customer_id and b.blocked_id = c.merchant_id)
           or (b.blocker_id = c.merchant_id and b.blocked_id = c.customer_id)
      )
  )
);

drop policy if exists "Participants send own chat messages" on public.chat_messages;
create policy "Participants send own chat messages" on public.chat_messages
for insert to authenticated
with check (
  sender_id = (select auth.uid())
  and exists (
    select 1 from public.chat_conversations c
    where c.id = chat_messages.conversation_id
      and ((select auth.uid()) = c.customer_id or (select auth.uid()) = c.merchant_id)
      and not exists (
        select 1 from public.chat_user_blocks b
        where (b.blocker_id = c.customer_id and b.blocked_id = c.merchant_id)
           or (b.blocker_id = c.merchant_id and b.blocked_id = c.customer_id)
      )
  )
);

drop policy if exists "Recipients mark messages read" on public.chat_messages;
create policy "Recipients mark messages read" on public.chat_messages
for update to authenticated
using (
  sender_id <> (select auth.uid())
  and exists (
    select 1 from public.chat_conversations c
    where c.id = chat_messages.conversation_id
      and ((select auth.uid()) = c.customer_id or (select auth.uid()) = c.merchant_id)
      and not exists (
        select 1 from public.chat_user_blocks b
        where (b.blocker_id = c.customer_id and b.blocked_id = c.merchant_id)
           or (b.blocker_id = c.merchant_id and b.blocked_id = c.customer_id)
      )
  )
)
with check (
  sender_id <> (select auth.uid())
  and exists (
    select 1 from public.chat_conversations c
    where c.id = chat_messages.conversation_id
      and ((select auth.uid()) = c.customer_id or (select auth.uid()) = c.merchant_id)
      and not exists (
        select 1 from public.chat_user_blocks b
        where (b.blocker_id = c.customer_id and b.blocked_id = c.merchant_id)
           or (b.blocker_id = c.merchant_id and b.blocked_id = c.customer_id)
      )
  )
);

drop policy if exists "Chat participants read media" on storage.objects;
create policy "Chat participants read media" on storage.objects
for select to authenticated
using (
  bucket_id = 'chat-media'
  and exists (
    select 1 from public.chat_conversations c
    where c.id::text = (storage.foldername(name))[1]
      and (c.customer_id = (select auth.uid()) or c.merchant_id = (select auth.uid()))
      and not exists (
        select 1 from public.chat_user_blocks b
        where (b.blocker_id = c.customer_id and b.blocked_id = c.merchant_id)
           or (b.blocker_id = c.merchant_id and b.blocked_id = c.customer_id)
      )
  )
);


create or replace function public.guard_chat_conversation_not_blocked()
returns trigger
language plpgsql
security definer
set search_path=''
as $$
begin
  if exists (
    select 1 from public.chat_user_blocks b
    where (b.blocker_id = new.customer_id and b.blocked_id = new.merchant_id)
       or (b.blocker_id = new.merchant_id and b.blocked_id = new.customer_id)
  ) then
    raise exception 'Chat is unavailable because one participant blocked the other';
  end if;
  return new;
end;
$$;

drop trigger if exists chat_conversation_block_guard on public.chat_conversations;
create trigger chat_conversation_block_guard
before insert or update of customer_id, merchant_id on public.chat_conversations
for each row execute function public.guard_chat_conversation_not_blocked();

revoke all on function public.guard_chat_conversation_not_blocked() from public, anon, authenticated;
