-- Changing a phone number invalidates prior verification and any public-sharing consent.
alter table public.profiles
  drop constraint if exists profiles_phone_public_requires_verified;
alter table public.profiles
  add constraint profiles_phone_public_requires_verified
  check (not phone_public or (phone_verified and phone is not null));

create or replace function public.protect_profile_security_fields()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
begin
  if auth.uid() is not null
     and pg_trigger_depth() = 1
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
      new.pos_api_key := null;
      new.phone_verified := false;
      new.phone_public := false;
    else
      new.role := old.role;
      new.is_verified := old.is_verified;
      new.is_pro := old.is_pro;
      new.pro_expires_at := old.pro_expires_at;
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
