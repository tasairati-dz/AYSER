-- Allow a user who requested to follow a private profile to view its public identity card.
drop policy if exists "Social profiles visible by privacy" on public.social_profiles;
create policy "Social profiles visible by privacy" on public.social_profiles
for select to authenticated
using (
  id = (select auth.uid())
  or profile_visibility = 'public'
  or exists (
    select 1 from public.social_follows f
    where f.follower_id = (select auth.uid())
      and f.following_id = social_profiles.id
  )
);
