-- Decouple merchant subscriptions from phone verification.
-- Free PRO trial is account-scoped; phone verification is intentionally not required.

alter table public.subscription_requests
  alter column phone drop not null;

alter table public.profiles
  add column if not exists pro_trial_claimed_at timestamptz;

create or replace function private.apply_ayser_pro_trial_entitlement()
returns trigger
language plpgsql
security definer
set search_path=''
as $$
begin
  if old.pro_trial_claimed_at is null and new.pro_trial_claimed_at is not null then
    update public.profiles
       set is_pro = true,
           pro_expires_at = now() + interval '7 days'
     where id = new.id;
  end if;
  return new;
end;
$$;

revoke all on function private.apply_ayser_pro_trial_entitlement() from public, anon, authenticated;

drop trigger if exists apply_ayser_pro_trial_entitlement on public.profiles;
create trigger apply_ayser_pro_trial_entitlement
after update of pro_trial_claimed_at on public.profiles
for each row
when (old.pro_trial_claimed_at is null and new.pro_trial_claimed_at is not null)
execute function private.apply_ayser_pro_trial_entitlement();

create or replace function public.claim_ayser_pro_trial()
returns jsonb
language plpgsql
security definer
set search_path=''
as $$
declare
  v_uid uuid := auth.uid();
  v_profile public.profiles%rowtype;
begin
  if v_uid is null then
    raise exception 'Authentication required';
  end if;

  select * into v_profile
    from public.profiles
   where id = v_uid
   for update;

  if not found or v_profile.role <> 'merchant' then
    return jsonb_build_object('success', false, 'message', 'التجربة المجانية مخصصة لحسابات التجار.');
  end if;

  if v_profile.pro_trial_claimed_at is not null then
    return jsonb_build_object('success', false, 'already_claimed', true);
  end if;

  if coalesce(v_profile.is_pro, false)
     and v_profile.pro_expires_at is not null
     and v_profile.pro_expires_at > now() then
    return jsonb_build_object('success', false, 'pro_active', true);
  end if;

  update public.profiles
     set pro_trial_claimed_at = now()
   where id = v_uid;

  return jsonb_build_object(
    'success', true,
    'duration_days', 7,
    'expires_at', now() + interval '7 days'
  );
end;
$$;

revoke all on function public.claim_ayser_pro_trial() from public, anon;
grant execute on function public.claim_ayser_pro_trial() to authenticated;
