-- Secure public profile and inventory views without exposing private profile fields.
-- Keep public-facing columns in a non-exposed schema, then expose SECURITY INVOKER wrappers.

create schema if not exists private;
revoke all on schema private from public, anon;
grant usage on schema private to authenticated;

create or replace view private.merchant_public_profiles_source
with (security_barrier = true) as
select
  p.id,
  p.full_name,
  p.phone,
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
    when jsonb_typeof(p.delivery_settings) = 'object' then
      jsonb_strip_nulls(jsonb_build_object(
        'local_fee', p.delivery_settings -> 'local_fee',
        'national_home_fee', p.delivery_settings -> 'national_home_fee',
        'stopdesk_fee', p.delivery_settings -> 'stopdesk_fee',
        'auto_respond_enabled', p.delivery_settings -> 'auto_respond_enabled',
        'wilaya_fees', p.delivery_settings -> 'wilaya_fees'
      ))
    else '{}'::jsonb
  end as delivery_settings
from public.profiles p
where p.role = 'merchant';

create or replace view private.merchant_public_inventory_source
with (security_barrier = true) as
select id, merchant_id, item_name, unit_price, barcode
from public.merchant_inventory;

create or replace view private.customer_public_profiles_source
with (security_barrier = true) as
select p.id, p.full_name, p.avatar_url, p.role
from public.profiles p
where p.role = 'customer'
  and exists (
    select 1 from public.merchant_reviews r
    where r.customer_id = p.id
  );

create or replace view private.request_customer_profiles_source
with (security_barrier = true) as
select p.id, p.full_name, p.phone, p.avatar_url, p.wilaya,
       p.municipality, p.latitude, p.longitude
from public.profiles p
where p.role = 'customer'
  and (
    p.id = auth.uid()
    or exists (
      select 1
      from public.quote_requests q
      join public.profiles viewer on viewer.id = auth.uid()
      where q.customer_id = p.id
        and viewer.role = 'merchant'
        and q.wilaya = viewer.wilaya
    )
  );

revoke all on private.merchant_public_profiles_source,
              private.merchant_public_inventory_source,
              private.customer_public_profiles_source,
              private.request_customer_profiles_source
from public, anon;
grant select on private.merchant_public_profiles_source,
                private.merchant_public_inventory_source,
                private.customer_public_profiles_source,
                private.request_customer_profiles_source
to authenticated;

create or replace view public.merchant_public_profiles
with (security_invoker = true, security_barrier = true) as
select * from private.merchant_public_profiles_source;

create or replace view public.merchant_public_inventory
with (security_invoker = true, security_barrier = true) as
select * from private.merchant_public_inventory_source;

create or replace view public.customer_public_profiles
with (security_invoker = true, security_barrier = true) as
select * from private.customer_public_profiles_source;

create or replace view public.request_customer_profiles
with (security_invoker = true, security_barrier = true) as
select * from private.request_customer_profiles_source;

revoke all on public.merchant_public_profiles,
              public.merchant_public_inventory,
              public.customer_public_profiles,
              public.request_customer_profiles
from public, anon;
grant select on public.merchant_public_profiles,
                public.merchant_public_inventory,
                public.customer_public_profiles,
                public.request_customer_profiles
to authenticated;

-- The base profiles table must only expose a user's own row.
drop policy if exists "Authenticated users read merchant storefront profiles"
  on public.profiles;
drop policy if exists "Users read own profile"
  on public.profiles;
create policy "Users read own profile"
  on public.profiles
  for select
  to authenticated
  using (id = (select auth.uid()));

-- Receipt uploads are authenticated already. Remove the broad public ALL policy
-- so anonymous users cannot upload, overwrite, or delete receipt objects.
drop policy if exists "Allow all receipts" on storage.objects;
