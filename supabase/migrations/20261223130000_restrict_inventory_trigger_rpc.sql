-- Trigger-only inventory functions must not be callable through PostgREST RPC.
revoke all on function public.deduct_inventory_for_delivered_order() from public, anon, authenticated;
revoke all on function public.notify_merchant_inventory_level() from public, anon, authenticated;
