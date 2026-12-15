-- Compatibility bridge for the older production UI.
-- The sentinel is not a PIN and cannot unlock the legacy 4-digit prompt.
-- The new UI removes this field in memory and uses profit_pin_enabled + the RPCs.
update public.profiles p
set delivery_settings =
      (coalesce(p.delivery_settings, '{}'::jsonb) - 'profit_pin')
      || jsonb_build_object(
           'profit_pin_enabled',
           exists (select 1 from private.merchant_profit_pins x where x.merchant_id = p.id),
           'profit_pin',
           '__SERVER_PIN__'
         ),
    profit_pin = null
where p.role = 'merchant';

create or replace function private.guard_merchant_profit_pin_fields()
returns trigger
language plpgsql
set search_path = pg_catalog
as $$
begin
  if current_user not in ('postgres', 'service_role') then
    if tg_op = 'INSERT' then
      new.profit_pin := null;
      new.delivery_settings :=
        coalesce(new.delivery_settings, '{}'::jsonb) - 'profit_pin' - 'profit_pin_enabled';
    else
      new.profit_pin := old.profit_pin;
      new.delivery_settings := coalesce(new.delivery_settings, '{}'::jsonb) - 'profit_pin';
      if coalesce(old.delivery_settings->>'profit_pin_enabled', 'false') = 'true' then
        new.delivery_settings := new.delivery_settings || jsonb_build_object('profit_pin_enabled', true);
      else
        new.delivery_settings := new.delivery_settings - 'profit_pin_enabled';
      end if;
    end if;

    if new.role = 'merchant' then
      new.delivery_settings :=
        coalesce(new.delivery_settings, '{}'::jsonb) || jsonb_build_object('profit_pin', '__SERVER_PIN__');
    end if;
  end if;
  return new;
end;
$$;

create or replace function private.merchant_set_profit_pin_impl(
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
  if v_uid is null then raise exception 'Authentication required'; end if;
  if not exists (select 1 from public.profiles p where p.id = v_uid and p.role = 'merchant') then
    raise exception 'Merchant account required';
  end if;
  if p_new_pin is null or p_new_pin !~ '^\d{4}$' then
    return jsonb_build_object('success', false, 'message', 'PIN must contain exactly four digits');
  end if;
  select * into v_pin from private.merchant_profit_pins where merchant_id = v_uid for update;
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
        || jsonb_build_object('profit_pin_enabled', true, 'profit_pin', '__SERVER_PIN__'),
      profit_pin = null
  where id = v_uid;
  return jsonb_build_object('success', true);
end;
$$;
