-- Add first-class social content formats for profile posts, Reels, and expiring Stories.
alter table public.social_posts
  add column if not exists content_type text not null default 'post',
  add column if not exists expires_at timestamptz;

do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conname = 'social_posts_content_type_check'
      and conrelid = 'public.social_posts'::regclass
  ) then
    alter table public.social_posts
      add constraint social_posts_content_type_check
      check (content_type in ('post', 'reel', 'story'));
  end if;
end $$;

create index if not exists social_posts_story_expiry_idx
  on public.social_posts (expires_at)
  where content_type = 'story';

create index if not exists social_posts_content_type_feed_idx
  on public.social_posts (content_type, created_at desc);
