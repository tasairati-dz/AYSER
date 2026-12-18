-- Enforce AYSER PRO access for merchant inventory writes and financial ledger reads.
-- Inventory remains readable by its owner after expiry; no merchant data is deleted.
alter table public.merchant_inventory enable row level security;

drop policy if exists "Allow merchants to select/delete their inventory" on public.merchant_inventory;
drop policy if exists "Merchants read own inventory" on public.merchant_inventory;
drop policy if exists "Active AYSER PRO merchants insert inventory" on public.merchant_inventory;
drop policy if exists "Active AYSER PRO merchants update inventory" on public.merchant_inventory;
drop policy if exists "Active AYSER PRO merchants delete inventory" on public.merchant_inventory;

create policy "Merchants read own inventory"
on public.merchant_inventory
for select
to authenticated
using (merchant_id = (select auth.uid()));

create policy "Active AYSER PRO merchants insert inventory"
on public.merchant_inventory
for insert
to authenticated
with check (
  merchant_id = (select auth.uid())
  and exists (
    select 1 from public.profiles p
    where p.id = (select auth.uid())
      and p.role = 'merchant'
      and p.is_pro = true
      and (p.pro_expires_at is null or p.pro_expires_at > now())
  )
);

create policy "Active AYSER PRO merchants update inventory"
on public.merchant_inventory
for update
to authenticated
using (
  merchant_id = (select auth.uid())
  and exists (
    select 1 from public.profiles p
    where p.id = (select auth.uid())
      and p.role = 'merchant'
      and p.is_pro = true
      and (p.pro_expires_at is null or p.pro_expires_at > now())
  )
)
with check (
  merchant_id = (select auth.uid())
  and exists (
    select 1 from public.profiles p
    where p.id = (select auth.uid())
      and p.role = 'merchant'
      and p.is_pro = true
      and (p.pro_expires_at is null or p.pro_expires_at > now())
  )
);

create policy "Active AYSER PRO merchants delete inventory"
on public.merchant_inventory
for delete
to authenticated
using (
  merchant_id = (select auth.uid())
  and exists (
    select 1 from public.profiles p
    where p.id = (select auth.uid())
      and p.role = 'merchant'
      and p.is_pro = true
      and (p.pro_expires_at is null or p.pro_expires_at > now())
  )
);

drop policy if exists "Merchants read own transactions" on public.merchant_transactions;
create policy "Active AYSER PRO merchants read own transactions"
on public.merchant_transactions
for select
to authenticated
using (
  merchant_id = (select auth.uid())
  and exists (
    select 1 from public.profiles p
    where p.id = (select auth.uid())
      and p.role = 'merchant'
      and p.is_pro = true
      and (p.pro_expires_at is null or p.pro_expires_at > now())
  )
);
