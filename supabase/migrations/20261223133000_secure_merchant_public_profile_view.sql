-- Run the public merchant profile view with caller privileges while keeping
-- its source view as the only sanitized projection of merchant data.
grant usage on schema private to anon, authenticated;
grant select on private.merchant_public_profiles_source to anon, authenticated;
alter view public.merchant_public_profiles set (security_invoker = true);
