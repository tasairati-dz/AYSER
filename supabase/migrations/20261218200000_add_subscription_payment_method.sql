-- Persist the exact payment rail chosen for each AYSER PRO request.
alter table public.subscription_requests
  add column if not exists payment_method text;

update public.subscription_requests
set payment_method = case
  when lower(coalesce(receipt_url,'')) like '%/redotpay/%'
       or upper(coalesce(payment_currency,'')) = 'USDT' then 'redotpay'
  when lower(coalesce(receipt_url,'')) like '%/baridimob/%'
       or upper(coalesce(payment_currency,'')) = 'DZD' then 'baridimob'
  else 'baridimob'
end
where payment_method is null;

alter table public.subscription_requests
  alter column payment_method set default 'baridimob';

alter table public.subscription_requests
  alter column payment_method set not null;

alter table public.subscription_requests
  drop constraint if exists subscription_requests_payment_method_check;

alter table public.subscription_requests
  add constraint subscription_requests_payment_method_check
  check (payment_method in ('baridimob','redotpay'));
