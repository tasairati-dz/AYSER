-- AYSER PRO: one permanent 7-day trial per eligible merchant identity.
-- This migration is committed to the development branch only; it is not applied to production.

create schema if not exists private;

alter table public.profiles
  add column if not exists pro_trial_claimed_at timestamptz;

create table if not exists private.ayser_pro_trial_claims (
  user_id uuid not null unique,
  phone_hash text not null unique,
  claimed_at timestamptz not null default now(),
  expires_at timestamptz not null
);

alter table private.ayser_pro_trial_claims enable row level security;
revoke all on table private.ayser_pro_trial_claims from public, anon, authenticated;

-- Keep the permanent claim marker immutable from ordinary client profile updates.
create or replace function public.protect_profile_security_fields()
returns trigger
language plpgsql
security definer
set search_path to ''
as $function$
begin
  if auth.uid() is not null
     and pg_trigger_depth() = 1
     and coalesce(current_setting('app.ayser_pro_trial_claim', true), '') <> 'on'
     and not exists (
       select 1 from public.profiles p
       where p.id = auth.uid() and p.role = 'admin'
     )
  then
    if tg_op = 'INSERT' then
      if new.role not in ('customer','merchant') then new.role := 'customer'; end if;
      new.is_verified := false;
      new.is_pro := false;
      new.pro_expires_at := null;
      new.pro_trial_claimed_at := null;
      new.pos_api_key := null;
      new.phone_verified := false;
      new.phone_public := false;
    else
      new.role := old.role;
      new.is_verified := old.is_verified;
      new.is_pro := old.is_pro;
      new.pro_expires_at := old.pro_expires_at;
      new.pro_trial_claimed_at := old.pro_trial_claimed_at;
      new.pos_api_key := old.pos_api_key;
      if new.phone is distinct from old.phone then
        new.phone_verified := false;
        new.phone_public := false;
      else
        new.phone_verified := old.phone_verified;
        if not old.phone_verified then new.phone_public := false; end if;
      end if;
    end if;
  end if;
  return new;
end;
$function$;

create or replace function public.claim_ayser_pro_trial()
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_uid uuid := auth.uid();
  v_profile public.profiles%rowtype;
  v_phone text;
  v_phone_hash text;
  v_claimed_at timestamptz := clock_timestamp();
  v_expires_at timestamptz;
begin
  if v_uid is null then
    return jsonb_build_object('success', false, 'message', 'Authentication required');
  end if;

  select * into v_profile
  from public.profiles
  where id = v_uid
  for update;

  if not found or v_profile.role <> 'merchant' then
    return jsonb_build_object('success', false, 'message', 'Merchant account required');
  end if;

  if v_profile.pro_trial_claimed_at is not null then
    return jsonb_build_object('success', false, 'already_claimed', true);
  end if;

  if v_profile.phone_verified is not true or nullif(btrim(v_profile.phone), '') is null then
    return jsonb_build_object('success', false, 'phone_verification_required', true);
  end if;

  if v_profile.is_pro is true
     and (v_profile.pro_expires_at is null or v_profile.pro_expires_at > now()) then
    return jsonb_build_object('success', false, 'pro_active', true);
  end if;

  -- Hash the verified phone so a deleted/re-created account cannot claim again
  -- using the same verified number. The raw phone number is never stored here.
  v_phone := regexp_replace(v_profile.phone, '[^0-9]', '', 'g');
  if length(v_phone) < 8 or length(v_phone) > 15 then
    return jsonb_build_object('success', false, 'phone_verification_required', true);
  end if;
  v_phone_hash := pg_catalog.encode(extensions.digest(pg_catalog.convert_to(v_phone, 'UTF8'), 'sha256'), 'hex');
  v_expires_at := v_claimed_at + interval '7 days';

  begin
    insert into private.ayser_pro_trial_claims(user_id, phone_hash, claimed_at, expires_at)
    values (v_uid, v_phone_hash, v_claimed_at, v_expires_at);
  exception when unique_violation then
    return jsonb_build_object('success', false, 'already_claimed', true);
  end;

  -- The custom transaction-local flag lets this authenticated RPC update only
  -- the protected entitlement fields while preserving the profile security trigger.
  perform pg_catalog.set_config('app.ayser_pro_trial_claim', 'on', true);

  update public.profiles
  set pro_trial_claimed_at = v_claimed_at,
      is_pro = true,
      pro_expires_at = v_expires_at
  where id = v_uid;

  update public.merchants
  set plan = 'pro',
      pro_expires_at = v_expires_at
  where id = v_uid or user_id = v_uid;

  if not found then
    insert into public.merchants(id, user_id, store_name, phone, plan, pro_expires_at)
    values (v_uid, v_uid, coalesce(v_profile.shop_name, v_profile.full_name, 'AYSER Merchant'),
            v_profile.phone, 'pro', v_expires_at);
  end if;

  return jsonb_build_object(
    'success', true,
    'duration_days', 7,
    'claimed_at', v_claimed_at,
    'expires_at', v_expires_at
  );
end;
$function$;

revoke all on function public.claim_ayser_pro_trial() from public, anon;
grant execute on function public.claim_ayser_pro_trial() to authenticated;
