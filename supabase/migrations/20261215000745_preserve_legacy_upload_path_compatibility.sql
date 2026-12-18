drop policy if exists "Authenticated Upload uploads" on storage.objects;
create policy "Authenticated Upload uploads"
on storage.objects for insert to authenticated
with check (
  bucket_id = 'uploads'
  and (storage.foldername(name))[1] in ('avatars','deals','market')
);
