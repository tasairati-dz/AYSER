-- Expose the active AYSER PRO entitlement to public merchant profile cards.
-- Only the active boolean is exposed; the private expiry timestamp remains in profiles.

create or replace view private.merchant_public_profiles_source as
select
  p.id,
  p.full_name,
  case when p.phone_verified and p.phone_public then p.phone else null::text end as phone,
  p.role,
  p.wilaya,
  p.municipality,
  p.shop_name,
  p.category,
  p.is_verified,
  p.created_at,
  p.avatar_url,
  p.latitude,
  p.longitude,
  p.commune,
  p.lat,
  p.lon,
  p.name,
  p.specialty,
  case
    when jsonb_typeof(p.delivery_settings) = 'object'::text then
      jsonb_strip_nulls(jsonb_build_object(
        'local_fee', p.delivery_settings -> 'local_fee',
        'national_home_fee', p.delivery_settings -> 'national_home_fee',
        'stopdesk_fee', p.delivery_settings -> 'stopdesk_fee',
        'auto_respond_enabled', p.delivery_settings -> 'auto_respond_enabled',
        'wilaya_fees', p.delivery_settings -> 'wilaya_fees'
      ))
    else '{}'::jsonb
  end as delivery_settings,
  (coalesce(p.is_pro, false) and (p.pro_expires_at is null or p.pro_expires_at > now())) as is_pro
from public.profiles p
where p.role = 'merchant'::text;

create or replace view public.merchant_public_profiles as
select
  id, full_name, phone, role, wilaya, municipality, shop_name, category,
  is_verified, created_at, avatar_url, latitude, longitude, commune, lat,
  lon, name, specialty, delivery_settings, is_pro
from private.merchant_public_profiles_source;
