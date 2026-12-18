-- Final cutover: financial ledger access is available only through the PIN-verified RPC.
drop policy if exists "Merchants read own transactions" on public.merchant_transactions;
revoke all on public.merchant_transactions from anon, authenticated;
