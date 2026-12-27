-- AYSER merchant store open/closed status
-- Existing shops remain open by default; merchants can close and reopen their own shop.
alter table public.profiles
  add column if not exists is_open boolean not null default true;

create or replace view private.merchant_public_profiles_source as
 select id, full_name,
    case when phone_verified and phone_public then phone else null::text end as phone,
    role, wilaya, municipality, shop_name, category, is_verified, created_at,
    avatar_url, latitude, longitude, commune, lat, lon, name, specialty,
    case when jsonb_typeof(delivery_settings) = 'object'::text then
      jsonb_strip_nulls(jsonb_build_object(
        'local_fee', delivery_settings -> 'local_fee'::text,
        'national_home_fee', delivery_settings -> 'national_home_fee'::text,
        'stopdesk_fee', delivery_settings -> 'stopdesk_fee'::text,
        'auto_respond_enabled', delivery_settings -> 'auto_respond_enabled'::text,
        'wilaya_fees', delivery_settings -> 'wilaya_fees'::text))
      else '{}'::jsonb end as delivery_settings,
    coalesce(is_pro, false) and (pro_expires_at is null or pro_expires_at > now()) as is_pro,
    coalesce(is_open, true) as is_open
 from public.profiles p
 where role = 'merchant'::text;

create or replace view public.merchant_public_profiles as
 select id, full_name, phone, role, wilaya, municipality, shop_name, category,
        is_verified, created_at, avatar_url, latitude, longitude, commune,
        lat, lon, name, specialty, delivery_settings, is_pro, is_open
 from private.merchant_public_profiles_source;

drop policy if exists "Merchants create offers on local open requests" on public.quote_offers;
create policy "Merchants create offers on local open requests"
on public.quote_offers for insert to authenticated
with check (
  merchant_id = (select auth.uid())
  and exists (
    select 1 from public.profiles p
    join public.quote_requests q on q.id = quote_offers.request_id
    where p.id = (select auth.uid())
      and p.role = 'merchant'
      and coalesce(p.is_open, true) = true
      and p.wilaya = q.wilaya
      and q.status = 'open'
  )
);
