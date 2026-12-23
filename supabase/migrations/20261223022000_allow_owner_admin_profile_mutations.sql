-- Permit only allowlisted AYSER owners to manage protected subscription and verification fields.
create or replace function public.protect_profile_security_fields()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if auth.uid() is not null
     and pg_trigger_depth() = 1
     and not exists (
       select 1 from public.profiles p
       where p.id = auth.uid() and p.role = 'admin'
     )
     and not private.is_ayser_owner()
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
$$;
revoke all on function public.protect_profile_security_fields() from public,anon,authenticated;
