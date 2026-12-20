-- AYSER account lifecycle controls: temporary deactivation and 30-day deletion requests.
-- This migration is staged in the development Git branch only; it is NOT applied to production.

alter table public.profiles
  add column if not exists account_status text not null default 'active',
  add column if not exists deactivated_at timestamptz;

alter table public.profiles
  add constraint profiles_account_status_check
  check (account_status in ('active','deactivated','pending_deletion'));

create schema if not exists private;

create table if not exists private.ayser_account_deletion_requests (
  user_id uuid primary key references public.profiles(id) on delete cascade,
  requested_at timestamptz not null default now(),
  scheduled_for timestamptz not null default (now() + interval '30 days'),
  reason text,
  status text not null default 'pending' check (status in ('pending','cancelled','completed')),
  cancelled_at timestamptz,
  completed_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

alter table private.ayser_account_deletion_requests enable row level security;
revoke all on private.ayser_account_deletion_requests from anon, authenticated;
grant usage on schema private to authenticated;

create or replace function private.guard_ayser_account_status()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if (new.account_status is distinct from old.account_status
      or new.deactivated_at is distinct from old.deactivated_at)
     and coalesce(current_setting('app.ayser_account_status_rpc', true), '') <> 'on' then
    raise exception 'Account status can only be changed through the account lifecycle actions';
  end if;
  return new;
end;
$$;

drop trigger if exists guard_ayser_account_status on public.profiles;
create trigger guard_ayser_account_status
before update of account_status, deactivated_at on public.profiles
for each row execute function private.guard_ayser_account_status();

create or replace function private.deactivate_my_ayser_account()
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare v_uid uuid := auth.uid();
begin
  if v_uid is null then raise exception 'Authentication required'; end if;
  perform set_config('app.ayser_account_status_rpc','on',true);
  update public.profiles
     set account_status = 'deactivated', deactivated_at = now()
   where id = v_uid and account_status = 'active';
  if not found then raise exception 'Account is not active or cannot be deactivated'; end if;
end;
$$;

create or replace function private.reactivate_my_ayser_account()
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare v_uid uuid := auth.uid();
begin
  if v_uid is null then raise exception 'Authentication required'; end if;
  perform set_config('app.ayser_account_status_rpc','on',true);
  update public.profiles
     set account_status = 'active', deactivated_at = null
   where id = v_uid and account_status = 'deactivated';
  if not found then raise exception 'Only temporarily deactivated accounts can be reactivated here'; end if;
end;
$$;

create or replace function private.request_my_ayser_account_deletion(p_reason text default null)
returns timestamptz
language plpgsql
security definer
set search_path = ''
as $$
declare v_uid uuid := auth.uid(); v_due timestamptz;
begin
  if v_uid is null then raise exception 'Authentication required'; end if;
  if length(coalesce(p_reason,'')) > 500 then raise exception 'Reason is too long'; end if;
  perform 1 from public.profiles where id = v_uid and account_status = 'active' for update;
  if not found then raise exception 'Account is not active or already has a lifecycle request'; end if;
  insert into private.ayser_account_deletion_requests(user_id, reason, requested_at, scheduled_for, status, updated_at)
  values (v_uid, nullif(btrim(p_reason),''), now(), now() + interval '30 days', 'pending', now())
  on conflict (user_id) do update
    set reason = excluded.reason,
        requested_at = excluded.requested_at,
        scheduled_for = excluded.scheduled_for,
        status = 'pending',
        cancelled_at = null,
        completed_at = null,
        updated_at = now()
    where private.ayser_account_deletion_requests.status = 'cancelled';
  select scheduled_for into v_due from private.ayser_account_deletion_requests
   where user_id = v_uid and status = 'pending';
  if v_due is null then raise exception 'A deletion request is already pending'; end if;
  perform set_config('app.ayser_account_status_rpc','on',true);
  update public.profiles set account_status = 'pending_deletion', deactivated_at = now() where id = v_uid;
  return v_due;
end;
$$;

create or replace function private.cancel_my_ayser_account_deletion()
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare v_uid uuid := auth.uid();
begin
  if v_uid is null then raise exception 'Authentication required'; end if;
  update private.ayser_account_deletion_requests
     set status = 'cancelled', cancelled_at = now(), updated_at = now()
   where user_id = v_uid and status = 'pending' and scheduled_for > now();
  if not found then raise exception 'No cancellable deletion request was found'; end if;
  perform set_config('app.ayser_account_status_rpc','on',true);
  update public.profiles set account_status = 'active', deactivated_at = null
   where id = v_uid and account_status = 'pending_deletion';
end;
$$;

-- Public RPC entry points are SECURITY INVOKER wrappers; privileged work stays in private schema.
create or replace function public.deactivate_my_ayser_account()
returns void language sql security invoker set search_path = ''
as $$ select private.deactivate_my_ayser_account(); $$;

create or replace function public.reactivate_my_ayser_account()
returns void language sql security invoker set search_path = ''
as $$ select private.reactivate_my_ayser_account(); $$;

create or replace function public.request_my_ayser_account_deletion(p_reason text default null)
returns timestamptz language sql security invoker set search_path = ''
as $$ select private.request_my_ayser_account_deletion(p_reason); $$;

create or replace function public.cancel_my_ayser_account_deletion()
returns void language sql security invoker set search_path = ''
as $$ select private.cancel_my_ayser_account_deletion(); $$;

revoke all on function private.deactivate_my_ayser_account() from public, anon;
revoke all on function private.reactivate_my_ayser_account() from public, anon;
revoke all on function private.request_my_ayser_account_deletion(text) from public, anon;
revoke all on function private.cancel_my_ayser_account_deletion() from public, anon;
grant execute on function private.deactivate_my_ayser_account() to authenticated;
grant execute on function private.reactivate_my_ayser_account() to authenticated;
grant execute on function private.request_my_ayser_account_deletion(text) to authenticated;
grant execute on function private.cancel_my_ayser_account_deletion() to authenticated;

revoke all on function public.deactivate_my_ayser_account() from public, anon;
revoke all on function public.reactivate_my_ayser_account() from public, anon;
revoke all on function public.request_my_ayser_account_deletion(text) from public, anon;
revoke all on function public.cancel_my_ayser_account_deletion() from public, anon;
grant execute on function public.deactivate_my_ayser_account() to authenticated;
grant execute on function public.reactivate_my_ayser_account() to authenticated;
grant execute on function public.request_my_ayser_account_deletion(text) to authenticated;
grant execute on function public.cancel_my_ayser_account_deletion() to authenticated;
