-- Keep subscription payment receipts private and scoped to their merchant/admin.
insert into storage.buckets (id,name,public,file_size_limit,allowed_mime_types)
values ('pro-receipts','pro-receipts',false,10485760,array['image/jpeg','image/png','image/webp']::text[])
on conflict (id) do update
set public=false,file_size_limit=excluded.file_size_limit,allowed_mime_types=excluded.allowed_mime_types;

drop policy if exists "Merchants upload own Pro receipts" on storage.objects;
create policy "Merchants upload own Pro receipts" on storage.objects
for insert to authenticated
with check (
  bucket_id='pro-receipts'
  and (storage.foldername(name))[1]=(select auth.uid())::text
  and exists(select 1 from public.profiles p where p.id=(select auth.uid()) and p.role='merchant')
);

drop policy if exists "Merchants and admins read Pro receipts" on storage.objects;
create policy "Merchants and admins read Pro receipts" on storage.objects
for select to authenticated
using (
  bucket_id='pro-receipts'
  and (
    (storage.foldername(name))[1]=(select auth.uid())::text
    or exists(select 1 from public.profiles p where p.id=(select auth.uid()) and p.role='admin')
  )
);

drop policy if exists "Merchants delete own Pro receipts" on storage.objects;
create policy "Merchants delete own Pro receipts" on storage.objects
for delete to authenticated
using (
  bucket_id='pro-receipts'
  and (storage.foldername(name))[1]=(select auth.uid())::text
);
