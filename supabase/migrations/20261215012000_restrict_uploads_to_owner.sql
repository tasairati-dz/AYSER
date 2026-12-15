drop policy if exists "Authenticated Upload uploads" on storage.objects;
create policy "Authenticated Upload uploads"
on storage.objects for insert to authenticated
with check (
  bucket_id = 'uploads'
  and (storage.foldername(name))[1] in ('avatars','deals','market')
  and (storage.foldername(name))[2] = (select auth.uid())::text
);
drop policy if exists "Users update own uploads" on storage.objects;
create policy "Users update own uploads"
on storage.objects for update to authenticated
using (
  bucket_id = 'uploads'
  and (storage.foldername(name))[1] in ('avatars','deals','market')
  and (storage.foldername(name))[2] = (select auth.uid())::text
)
with check (
  bucket_id = 'uploads'
  and (storage.foldername(name))[1] in ('avatars','deals','market')
  and (storage.foldername(name))[2] = (select auth.uid())::text
);
update storage.buckets
set file_size_limit = 15728640,
    allowed_mime_types = array['image/jpeg']::text[]
where id = 'uploads';
