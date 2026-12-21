-- AYSER social foundation: public identity, community feed, follows, likes, comments and private media.
create table if not exists public.social_profiles (
  id uuid primary key references public.profiles(id) on delete cascade,
  display_name text not null,
  avatar_url text,
  role text not null default 'customer' check (role in ('customer','merchant')),
  shop_name text,
  wilaya text,
  bio text not null default '',
  profile_visibility text not null default 'public' check (profile_visibility in ('public','private')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create table if not exists public.social_posts (
  id uuid primary key default gen_random_uuid(),
  author_id uuid not null references public.social_profiles(id) on delete cascade,
  body text,
  media_paths text[] not null default '{}',
  visibility text not null default 'public' check (visibility in ('public','followers')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint social_posts_body_or_media check (coalesce(length(trim(body)),0)>0 or cardinality(media_paths)>0),
  constraint social_posts_body_length check (body is null or length(body)<=3000),
  constraint social_posts_media_limit check (cardinality(media_paths)<=10)
);
create table if not exists public.social_follows (
  id uuid primary key default gen_random_uuid(),
  follower_id uuid not null references public.social_profiles(id) on delete cascade,
  following_id uuid not null references public.social_profiles(id) on delete cascade,
  status text not null default 'accepted' check (status in ('pending','accepted')),
  created_at timestamptz not null default now(),
  constraint social_follows_no_self check (follower_id<>following_id),
  constraint social_follows_unique unique (follower_id,following_id)
);
create table if not exists public.social_likes (
  id uuid primary key default gen_random_uuid(),
  post_id uuid not null references public.social_posts(id) on delete cascade,
  user_id uuid not null references public.social_profiles(id) on delete cascade,
  created_at timestamptz not null default now(),
  constraint social_likes_unique unique(post_id,user_id)
);
create table if not exists public.social_comments (
  id uuid primary key default gen_random_uuid(),
  post_id uuid not null references public.social_posts(id) on delete cascade,
  user_id uuid not null references public.social_profiles(id) on delete cascade,
  body text not null check(length(trim(body)) between 1 and 1500),
  created_at timestamptz not null default now()
);

create index if not exists social_posts_feed_idx on public.social_posts(created_at desc);
create index if not exists social_posts_author_idx on public.social_posts(author_id,created_at desc);
create index if not exists social_follows_following_status_idx on public.social_follows(following_id,status);
create index if not exists social_follows_follower_status_idx on public.social_follows(follower_id,status);
create index if not exists social_likes_post_idx on public.social_likes(post_id);
create index if not exists social_comments_post_idx on public.social_comments(post_id,created_at);

create or replace function public.sync_social_profile_from_profile()
returns trigger language plpgsql security definer set search_path=public,pg_temp as $$
begin
  insert into public.social_profiles(id,display_name,avatar_url,role,shop_name,wilaya)
  values(new.id,coalesce(nullif(trim(new.full_name),''),nullif(trim(new.name),''),'عضو أيسر'),
    new.avatar_url,case when new.role='merchant' then 'merchant' else 'customer' end,new.shop_name,new.wilaya)
  on conflict(id) do update set display_name=excluded.display_name,avatar_url=excluded.avatar_url,
    role=excluded.role,shop_name=excluded.shop_name,wilaya=excluded.wilaya,updated_at=now();
  return new;
end $$;
revoke all on function public.sync_social_profile_from_profile() from public,anon,authenticated;
drop trigger if exists trg_sync_social_profile_from_profile on public.profiles;
create trigger trg_sync_social_profile_from_profile after insert or update of full_name,name,avatar_url,role,shop_name,wilaya
on public.profiles for each row execute function public.sync_social_profile_from_profile();
insert into public.social_profiles(id,display_name,avatar_url,role,shop_name,wilaya)
select p.id,coalesce(nullif(trim(p.full_name),''),nullif(trim(p.name),''),'عضو أيسر'),p.avatar_url,
  case when p.role='merchant' then 'merchant' else 'customer' end,p.shop_name,p.wilaya
from public.profiles p on conflict(id) do update set display_name=excluded.display_name,
avatar_url=excluded.avatar_url,role=excluded.role,shop_name=excluded.shop_name,wilaya=excluded.wilaya,updated_at=now();

create or replace function public.set_social_follow_status()
returns trigger language plpgsql security definer set search_path=public,pg_temp as $$
begin
  if exists(select 1 from public.social_profiles sp where sp.id=new.following_id and sp.profile_visibility='private')
  then new.status:='pending'; else new.status:='accepted'; end if;
  return new;
end $$;
revoke all on function public.set_social_follow_status() from public,anon,authenticated;
drop trigger if exists trg_set_social_follow_status on public.social_follows;
create trigger trg_set_social_follow_status before insert on public.social_follows
for each row execute function public.set_social_follow_status();

alter table public.social_profiles enable row level security;
alter table public.social_posts enable row level security;
alter table public.social_follows enable row level security;
alter table public.social_likes enable row level security;
alter table public.social_comments enable row level security;
revoke all on public.social_profiles,public.social_posts,public.social_follows,public.social_likes,public.social_comments from public,anon,authenticated;
grant select,update(display_name,avatar_url,bio,profile_visibility) on public.social_profiles to authenticated;
grant select,insert,update,delete on public.social_posts to authenticated;
grant select,insert,delete on public.social_follows to authenticated;
grant update(status) on public.social_follows to authenticated;
grant select,insert,delete on public.social_likes to authenticated;
grant select,insert,delete on public.social_comments to authenticated;

drop policy if exists "Social profiles visible by privacy" on public.social_profiles;
create policy "Social profiles visible by privacy" on public.social_profiles for select to authenticated
using(id=(select auth.uid()) or profile_visibility='public' or exists(
 select 1 from public.social_follows f where f.follower_id=(select auth.uid())
 and f.following_id=social_profiles.id and f.status='accepted'));
drop policy if exists "Users update own social profile" on public.social_profiles;
create policy "Users update own social profile" on public.social_profiles for update to authenticated
using(id=(select auth.uid())) with check(id=(select auth.uid()));

drop policy if exists "Social posts visible by post and profile privacy" on public.social_posts;
create policy "Social posts visible by post and profile privacy" on public.social_posts for select to authenticated
using(author_id=(select auth.uid()) or exists(
 select 1 from public.social_profiles sp where sp.id=social_posts.author_id and (
  (sp.profile_visibility='public' and social_posts.visibility='public') or exists(
   select 1 from public.social_follows f where f.follower_id=(select auth.uid())
   and f.following_id=sp.id and f.status='accepted'))));
drop policy if exists "Users publish own social posts" on public.social_posts;
create policy "Users publish own social posts" on public.social_posts for insert to authenticated
with check(author_id=(select auth.uid()) and exists(select 1 from public.social_profiles sp where sp.id=author_id));
drop policy if exists "Authors update own social posts" on public.social_posts;
create policy "Authors update own social posts" on public.social_posts for update to authenticated
using(author_id=(select auth.uid())) with check(author_id=(select auth.uid()));
drop policy if exists "Authors delete own social posts" on public.social_posts;
create policy "Authors delete own social posts" on public.social_posts for delete to authenticated
using(author_id=(select auth.uid()));

drop policy if exists "Social follows visible to participants and public counts" on public.social_follows;
create policy "Social follows visible to participants and public counts" on public.social_follows for select to authenticated
using(status='accepted' or follower_id=(select auth.uid()) or following_id=(select auth.uid()));
drop policy if exists "Users follow other profiles" on public.social_follows;
create policy "Users follow other profiles" on public.social_follows for insert to authenticated
with check(follower_id=(select auth.uid()) and follower_id<>following_id);
drop policy if exists "Participants remove social follows" on public.social_follows;
create policy "Participants remove social follows" on public.social_follows for delete to authenticated
using(follower_id=(select auth.uid()) or following_id=(select auth.uid()));
drop policy if exists "Profile owners accept follow requests" on public.social_follows;
create policy "Profile owners accept follow requests" on public.social_follows for update to authenticated
using(following_id=(select auth.uid()) and status='pending')
with check(following_id=(select auth.uid()) and status='accepted');

drop policy if exists "Social likes visible for visible posts" on public.social_likes;
create policy "Social likes visible for visible posts" on public.social_likes for select to authenticated
using(exists(select 1 from public.social_posts p where p.id=post_id));
drop policy if exists "Users like visible social posts" on public.social_likes;
create policy "Users like visible social posts" on public.social_likes for insert to authenticated
with check(user_id=(select auth.uid()) and exists(select 1 from public.social_posts p where p.id=post_id));
drop policy if exists "Users remove own social likes" on public.social_likes;
create policy "Users remove own social likes" on public.social_likes for delete to authenticated
using(user_id=(select auth.uid()));

drop policy if exists "Comments visible for visible posts" on public.social_comments;
create policy "Comments visible for visible posts" on public.social_comments for select to authenticated
using(exists(select 1 from public.social_posts p where p.id=post_id));
drop policy if exists "Users comment on visible social posts" on public.social_comments;
create policy "Users comment on visible social posts" on public.social_comments for insert to authenticated
with check(user_id=(select auth.uid()) and exists(select 1 from public.social_posts p where p.id=post_id));
drop policy if exists "Users delete own social comments" on public.social_comments;
create policy "Users delete own social comments" on public.social_comments for delete to authenticated
using(user_id=(select auth.uid()));

insert into storage.buckets(id,name,public,file_size_limit,allowed_mime_types)
values('social-media','social-media',false,20971520,array['image/jpeg','image/png','image/webp','image/gif','video/mp4','video/webm']::text[])
on conflict(id) do update set public=false,file_size_limit=excluded.file_size_limit,allowed_mime_types=excluded.allowed_mime_types;
drop policy if exists "Social media owner uploads" on storage.objects;
create policy "Social media owner uploads" on storage.objects for insert to authenticated
with check(bucket_id='social-media' and (storage.foldername(name))[1]=(select auth.uid())::text);
drop policy if exists "Social media visible post media reads" on storage.objects;
create policy "Social media visible post media reads" on storage.objects for select to authenticated
using(bucket_id='social-media' and exists(select 1 from public.social_posts p where name=any(p.media_paths)));
drop policy if exists "Social media owner deletes" on storage.objects;
create policy "Social media owner deletes" on storage.objects for delete to authenticated
using(bucket_id='social-media' and (storage.foldername(name))[1]=(select auth.uid())::text);

do $$ begin
 if exists(select 1 from pg_publication where pubname='supabase_realtime') then
  if not exists(select 1 from pg_publication_tables where pubname='supabase_realtime' and schemaname='public' and tablename='social_posts') then
   alter publication supabase_realtime add table public.social_posts;
  end if;
  if not exists(select 1 from pg_publication_tables where pubname='supabase_realtime' and schemaname='public' and tablename='social_comments') then
   alter publication supabase_realtime add table public.social_comments;
  end if;
 end if;
end $$;
