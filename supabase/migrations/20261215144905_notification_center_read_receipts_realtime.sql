-- Per-user read receipts for broadcast notifications + realtime delivery to the app.
create table if not exists public.user_notification_reads (
  id uuid primary key default gen_random_uuid(),
  notification_id uuid not null references public.app_notifications(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  read_at timestamptz not null default now(),
  constraint user_notification_reads_unique unique (notification_id, user_id)
);

create index if not exists idx_user_notification_reads_user
  on public.user_notification_reads(user_id, notification_id);

alter table public.user_notification_reads enable row level security;
revoke all on public.user_notification_reads from public, anon;
grant select, insert on public.user_notification_reads to authenticated;

drop policy if exists "Users read own notification receipts" on public.user_notification_reads;
create policy "Users read own notification receipts"
on public.user_notification_reads for select to authenticated
using (user_id = (select auth.uid()));

drop policy if exists "Users create own notification receipts" on public.user_notification_reads;
create policy "Users create own notification receipts"
on public.user_notification_reads for insert to authenticated
with check (user_id = (select auth.uid()));

-- Realtime is needed for the notification bell badge and open notification center.
do $$
begin
  if not exists (
    select 1 from pg_publication_tables
    where pubname = 'supabase_realtime'
      and schemaname = 'public'
      and tablename = 'app_notifications'
  ) then
    alter publication supabase_realtime add table public.app_notifications;
  end if;
  if not exists (
    select 1 from pg_publication_tables
    where pubname = 'supabase_realtime'
      and schemaname = 'public'
      and tablename = 'user_notification_reads'
  ) then
    alter publication supabase_realtime add table public.user_notification_reads;
  end if;
end $$;
