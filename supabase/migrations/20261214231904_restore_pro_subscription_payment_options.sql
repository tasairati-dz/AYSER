alter table public.subscription_requests
  add column if not exists payment_currency text not null default 'DZD',
  add column if not exists payment_amount numeric not null default 1000,
  add column if not exists duration_days integer not null default 30;

alter table public.subscription_requests
  drop constraint if exists subscription_requests_payment_amount_check;
alter table public.subscription_requests
  add constraint subscription_requests_payment_amount_check
  check (
    (payment_currency='DZD' and payment_amount=1000)
    or (payment_currency='USDT' and payment_amount=4)
  );

alter table public.subscription_requests
  drop constraint if exists subscription_requests_payment_currency_check;
alter table public.subscription_requests
  add constraint subscription_requests_payment_currency_check
  check (payment_currency in ('DZD','USDT'));

alter table public.subscription_requests
  drop constraint if exists subscription_requests_duration_days_check;
alter table public.subscription_requests
  add constraint subscription_requests_duration_days_check
  check (duration_days=30);

create unique index if not exists subscription_requests_one_pending_per_merchant
on public.subscription_requests(merchant_id)
where status='pending';
