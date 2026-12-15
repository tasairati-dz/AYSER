-- Restore owner-scoped uploads while preserving legacy folder names.
-- All current client upload paths use <folder>/<auth.uid()>/<filename>.
drop policy if exists "Authenticated Upload uploads" on storage.objects;

create policy "Authenticated Upload uploads"
on storage.objects for insert to authenticated
with check (
  bucket_id = 'uploads'
  and (storage.foldername(name))[1] in ('avatars', 'deals', 'market')
  and (storage.foldername(name))[2] = (select auth.uid())::text
);
