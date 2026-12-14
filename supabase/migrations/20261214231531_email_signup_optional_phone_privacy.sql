-- Add email-account support with optional phone numbers and private phone visibility.
alter table public.profiles
  alter column phone drop not null,
  add column if not exists phone_verified boolean not null default false,
  add column if not exists phone_public boolean not null default false;

update public.profiles set phone_verified=false, phone_public=false;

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
      new.phone_verified := old.phone_verified;
      if not old.phone_verified then new.phone_public := false; end if;
    end if;
  end if;
  return new;
end;
$function$;

create or replace view private.merchant_public_profiles_source
with (security_barrier=true)
as
select
  id,
  full_name,
  case when phone_verified and phone_public then phone else null end as phone,
  role,
  wilaya,
  municipality,
  shop_name,
  category,
  is_verified,
  created_at,
  avatar_url,
  latitude,
  longitude,
  commune,
  lat,
  lon,
  name,
  specialty,
  case
    when jsonb_typeof(delivery_settings)='object' then
      jsonb_strip_nulls(jsonb_build_object(
        'local_fee',delivery_settings->'local_fee',
        'national_home_fee',delivery_settings->'national_home_fee',
        'stopdesk_fee',delivery_settings->'stopdesk_fee',
        'auto_respond_enabled',delivery_settings->'auto_respond_enabled',
        'wilaya_fees',delivery_settings->'wilaya_fees'
      ))
    else '{}'::jsonb
  end as delivery_settings
from public.profiles p
where role='merchant';

create or replace view private.request_customer_profiles_source
with (security_barrier=true)
as
select
  id,
  full_name,
  case when phone_verified and phone_public then phone else null end as phone,
  avatar_url,
  wilaya,
  municipality,
  latitude,
  longitude
from public.profiles p
where role='customer'
  and (
    id=auth.uid()
    or exists (
      select 1
      from public.quote_requests q
      join public.profiles viewer on viewer.id=auth.uid()
      where q.customer_id=p.id
        and viewer.role='merchant'
        and q.wilaya=viewer.wilaya
    )
  );

create or replace function private.handle_new_auth_user_profile()
returns trigger
language plpgsql
security definer
set search_path=public,pg_temp
as $$
declare
  v_meta jsonb := coalesce(new.raw_user_meta_data,'{}'::jsonb);
  v_role text;
  v_name text;
  v_wilaya text;
  v_phone text;
  v_shop text;
begin
  if v_meta->>'tasairati_profile' is distinct from 'true' then
    return new;
  end if;

  v_name:=nullif(trim(v_meta->>'full_name'),'');
  v_wilaya:=nullif(trim(v_meta->>'wilaya'),'');
  v_role:=case when v_meta->>'role'='merchant' then 'merchant' else 'customer' end;
  v_phone:=nullif(trim(v_meta->>'phone'),'');
  v_shop:=nullif(trim(v_meta->>'shop_name'),'');

  if v_name is null or v_wilaya is null then
    raise exception 'Profile name and wilaya are required';
  end if;
  if v_role='merchant' and v_shop is null then
    raise exception 'Merchant shop name is required';
  end if;
  if v_phone is not null and exists(select 1 from public.profiles p where p.phone=v_phone) then
    raise exception 'This phone number is already linked to an account';
  end if;

  insert into public.profiles(
    id,full_name,phone,role,wilaya,municipality,shop_name,category,avatar_url,phone_verified,phone_public
  ) values (
    new.id,v_name,v_phone,v_role,v_wilaya,
    nullif(trim(v_meta->>'municipality'),''),
    case when v_role='merchant' then v_shop else null end,
    case when v_role='merchant' then nullif(trim(v_meta->>'category'),'') else null end,
    nullif(trim(v_meta->>'avatar_url'),''),
    false,false
  )
  on conflict (id) do nothing;

  return new;
end;
$$;

revoke all on function private.handle_new_auth_user_profile() from public,anon,authenticated;
drop trigger if exists on_auth_user_created_tasairati_profile on auth.users;
create trigger on_auth_user_created_tasairati_profile
after insert on auth.users
for each row execute function private.handle_new_auth_user_profile();
