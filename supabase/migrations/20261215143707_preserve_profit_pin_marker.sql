-- Keep the UI marker synchronized with server-owned PIN state.
-- Authenticated clients must not be able to hide an existing PIN or mark an unset PIN as configured.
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
  end if;
  return new;
end;
$$;
