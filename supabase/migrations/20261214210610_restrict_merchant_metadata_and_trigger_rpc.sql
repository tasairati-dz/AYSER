-- Final least-privilege hardening for merchant metadata and trigger-only function.
-- The app reads storefront data from merchant_public_profiles, not public.merchants.
DROP POLICY IF EXISTS "Public can view merchant storefronts" ON public.merchants;

-- Trigger functions do not need client EXECUTE privileges.
-- Keep the trigger attached; revoke only direct RPC execution.
REVOKE EXECUTE ON FUNCTION public.protect_profile_security_fields()
  FROM PUBLIC, anon, authenticated;
