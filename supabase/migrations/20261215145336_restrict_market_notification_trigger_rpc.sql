-- Trigger-only function: do not expose it as an RPC endpoint.
revoke all on function public.notify_tasairati_market_event() from public, anon, authenticated;
grant execute on function public.notify_tasairati_market_event() to service_role;
