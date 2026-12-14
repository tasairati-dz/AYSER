create or replace function private.protect_subscription_request_insert()
returns trigger
language plpgsql
security definer
set search_path=public,private,pg_temp
as $$
declare
  v_uid uuid:=auth.uid();
  v_merchant record;
begin
  if v_uid is null then return new; end if;
  if new.merchant_id is distinct from v_uid then
    raise exception 'You can only create your own subscription request';
  end if;

  select p.full_name,p.shop_name,p.role into v_merchant
  from public.profiles p where p.id=v_uid;
  if not found or v_merchant.role<>'merchant' then
    raise exception 'Only merchant accounts can request Pro';
  end if;

  if coalesce(new.receipt_url,'') = '' then
    raise exception 'Payment receipt is required';
  end if;

  if new.receipt_url not like v_uid::text || '/%'
     and not (
       new.receipt_url like 'https://ciiehtavsfaoacafwcxe.supabase.co/storage/v1/object/public/receipts/%'
     ) then
    raise exception 'Receipt must belong to your private Pro folder or legacy receipts bucket';
  end if;

  new.merchant_name:=coalesce(v_merchant.shop_name,v_merchant.full_name);
  new.status:='pending';
  new.created_at:=now();
  return new;
end;
$$;

revoke all on function private.protect_subscription_request_insert() from public,anon,authenticated;
drop trigger if exists protect_subscription_request_insert on public.subscription_requests;
create trigger protect_subscription_request_insert
before insert on public.subscription_requests
for each row execute function private.protect_subscription_request_insert();

drop policy if exists "Merchants create own subscription requests" on public.subscription_requests;
create policy "Merchants create own subscription requests" on public.subscription_requests
for insert to authenticated
with check (
  merchant_id=(select auth.uid())
  and status='pending'
);
