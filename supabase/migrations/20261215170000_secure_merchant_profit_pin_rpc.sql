-- Server-side protection for merchant financial data.
-- Legacy plaintext PINs are migrated to bcrypt hashes and removed from profiles JSON.

create table if not exists private.merchant_profit_pins (
  merchant_id uuid primary key references public.profiles(id) on delete cascade,
  pin_hash text not null,
  failed_attempts integer not null default 0 check (failed_attempts >= 0),
  locked_until timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

alter table private.merchant_profit_pins enable row level security;
revoke all on table private.merchant_profit_pins from public, anon, authenticated;

-- Migrate valid legacy 4-digit PINs without ever returning their plaintext.
insert into private.merchant_profit_pins (merchant_id, pin_hash)
select p.id, extensions.crypt(p.delivery_settings->>'profit_pin', extensions.gen_salt('bf', 12))
from public.profiles p
where coalesce(p.delivery_settings->>'profit_pin', '') ~ '^\d{4}$'
on conflict (merchant_id) do nothing;

update public.profiles p
set delivery_settings =
      (coalesce(p.delivery_settings, '{}'::jsonb) - 'profit_pin')
      || jsonb_build_object(
           'profit_pin_enabled',
           exists (select 1 from private.merchant_profit_pins x where x.merchant_id = p.id)
         ),
    profit_pin = null
where coalesce(p.delivery_settings, '{}'::jsonb) ? 'profit_pin'
   or p.profit_pin is not null;

-- Prevent clients from reintroducing plaintext PINs through their own profile row.
create or replace function private.guard_merchant_profit_pin_fields()
returns trigger
language plpgsql
set search_path = pg_catalog
as $$
begin
  if current_user not in ('postgres', 'service_role') then
    if tg_op = 'INSERT' then
      new.profit_pin := null;
    else
      new.profit_pin := old.profit_pin;
    end if;
    if new.delivery_settings is not null and new.delivery_settings ? 'profit_pin' then
      new.delivery_settings := new.delivery_settings - 'profit_pin';
    end if;
  end if;
  return new;
end;
$$;

drop trigger if exists guard_merchant_profit_pin_fields on public.profiles;
create trigger guard_merchant_profit_pin_fields
before insert or update on public.profiles
for each row execute function private.guard_merchant_profit_pin_fields();

create or replace function public.merchant_get_transactions(p_pin text)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private, extensions
as $$
declare
  v_uid uuid := auth.uid();
  v_pin private.merchant_profit_pins%rowtype;
  v_attempts integer;
  v_transactions jsonb;
begin
  if v_uid is null then
    raise exception 'Authentication required';
  end if;

  if not exists (
    select 1 from public.profiles p
    where p.id = v_uid and p.role = 'merchant'
  ) then
    raise exception 'Merchant account required';
  end if;

  select * into v_pin
  from private.merchant_profit_pins
  where merchant_id = v_uid
  for update;

  if not found then
    return jsonb_build_object('authorized', false, 'needs_setup', true);
  end if;

  if v_pin.locked_until is not null and v_pin.locked_until > now() then
    return jsonb_build_object('authorized', false, 'locked_until', v_pin.locked_until);
  end if;

  if p_pin is null or p_pin !~ '^\d{4}$'
     or extensions.crypt(p_pin, v_pin.pin_hash) <> v_pin.pin_hash then
    v_attempts := coalesce(v_pin.failed_attempts, 0) + 1;
    update private.merchant_profit_pins
    set failed_attempts = v_attempts,
        locked_until = case when v_attempts >= 5 then now() + interval '15 minutes' else null end,
        updated_at = now()
    where merchant_id = v_uid;

    if v_attempts >= 5 then
      return jsonb_build_object('authorized', false, 'locked_until', now() + interval '15 minutes');
    end if;
    return jsonb_build_object('authorized', false, 'remaining_attempts', 5 - v_attempts);
  end if;

  update private.merchant_profit_pins
  set failed_attempts = 0, locked_until = null, updated_at = now()
  where merchant_id = v_uid;

  select coalesce(jsonb_agg(to_jsonb(t) order by t.transaction_at desc), '[]'::jsonb)
  into v_transactions
  from (
    select *
    from public.merchant_transactions
    where merchant_id = v_uid
    order by transaction_at desc
    limit 1000
  ) t;

  return jsonb_build_object('authorized', true, 'transactions', v_transactions);
end;
$$;

create or replace function public.merchant_set_profit_pin(
  p_new_pin text,
  p_current_pin text default null
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private, extensions
as $$
declare
  v_uid uuid := auth.uid();
  v_pin private.merchant_profit_pins%rowtype;
  v_attempts integer;
begin
  if v_uid is null then
    raise exception 'Authentication required';
  end if;

  if not exists (
    select 1 from public.profiles p
    where p.id = v_uid and p.role = 'merchant'
  ) then
    raise exception 'Merchant account required';
  end if;

  if p_new_pin is null or p_new_pin !~ '^\d{4}$' then
    return jsonb_build_object('success', false, 'message', 'PIN must contain exactly four digits');
  end if;

  select * into v_pin
  from private.merchant_profit_pins
  where merchant_id = v_uid
  for update;

  if found then
    if v_pin.locked_until is not null and v_pin.locked_until > now() then
      return jsonb_build_object('success', false, 'locked_until', v_pin.locked_until);
    end if;

    if p_current_pin is null or p_current_pin !~ '^\d{4}$'
       or extensions.crypt(p_current_pin, v_pin.pin_hash) <> v_pin.pin_hash then
      v_attempts := coalesce(v_pin.failed_attempts, 0) + 1;
      update private.merchant_profit_pins
      set failed_attempts = v_attempts,
          locked_until = case when v_attempts >= 5 then now() + interval '15 minutes' else null end,
          updated_at = now()
      where merchant_id = v_uid;

      if v_attempts >= 5 then
        return jsonb_build_object('success', false, 'locked_until', now() + interval '15 minutes');
      end if;
      return jsonb_build_object('success', false, 'remaining_attempts', 5 - v_attempts);
    end if;
  end if;

  insert into private.merchant_profit_pins (merchant_id, pin_hash, failed_attempts, locked_until, updated_at)
  values (v_uid, extensions.crypt(p_new_pin, extensions.gen_salt('bf', 12)), 0, null, now())
  on conflict (merchant_id) do update
    set pin_hash = excluded.pin_hash,
        failed_attempts = 0,
        locked_until = null,
        updated_at = now();

  update public.profiles
  set delivery_settings =
        (coalesce(delivery_settings, '{}'::jsonb) - 'profit_pin')
        || jsonb_build_object('profit_pin_enabled', true),
      profit_pin = null
  where id = v_uid;

  return jsonb_build_object('success', true);
end;
$$;

-- Explicitly restrict the public RPC surface to signed-in users.
revoke all on function public.merchant_get_transactions(text) from public, anon;
revoke all on function public.merchant_set_profit_pin(text, text) from public, anon;
grant execute on function public.merchant_get_transactions(text) to authenticated;
grant execute on function public.merchant_set_profit_pin(text, text) to authenticated;

-- Financial rows are no longer directly selectable from the client.
drop policy if exists "Merchants read own transactions" on public.merchant_transactions;
revoke all on public.merchant_transactions from anon, authenticated;
