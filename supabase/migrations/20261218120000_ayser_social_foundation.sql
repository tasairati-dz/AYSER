-- AYSER social foundation: isolated public profile data, feed, follows, stories and moderation.
create table if not exists public.social_profiles (
  id uuid primary key references public.profiles(id) on delete cascade,
  display_name text not null default '',
  bio text not null default '',
  avatar_url text,
  role text not null default 'customer' check (role in ('customer','merchant')),
  shop_name text,
  wilaya text,
  visibility text not null default 'public' check (visibility in ('public','private')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create or replace function public.sync_social_profile_from_profile()
returns trigger language plpgsql security definer set search_path='' as $$
begin
  insert into public.social_profiles(id,display_name,avatar_url,role,shop_name,wilaya)
  values(new.id,coalesce(new.full_name,''),new.avatar_url,coalesce(new.role,'customer'),new.shop_name,new.wilaya)
  on conflict(id) do update set display_name=excluded.display_name,avatar_url=excluded.avatar_url,
    role=excluded.role,shop_name=excluded.shop_name,wilaya=excluded.wilaya,updated_at=now();
  return new;
end;
$$;
drop trigger if exists sync_social_profile_after_profile_write on public.profiles;
create trigger sync_social_profile_after_profile_write after insert or update of full_name,avatar_url,role,shop_name,wilaya
on public.profiles for each row execute function public.sync_social_profile_from_profile();
insert into public.social_profiles(id,display_name,avatar_url,role,shop_name,wilaya)
select id,coalesce(full_name,''),avatar_url,coalesce(role,'customer'),shop_name,wilaya from public.profiles
on conflict(id) do nothing;

create table if not exists public.social_posts (
 id uuid primary key default gen_random_uuid(), author_id uuid not null references public.social_profiles(id) on delete cascade,
 body text, media_paths text[] not null default '{}', visibility text not null default 'public' check(visibility in ('public','followers')),
 created_at timestamptz not null default now(), updated_at timestamptz not null default now(), deleted_at timestamptz,
 check(length(coalesce(body,''))>0 or cardinality(media_paths)>0)
);
-- Media paths must belong to the author. Without this guard, a user could
-- reference another user's private object from a public post/story.
create or replace function public.guard_social_media_owner_path()
returns trigger language plpgsql set search_path='' as $$
declare media_path text;
begin
 if tg_table_name='social_posts' then
  foreach media_path in array coalesce(new.media_paths,'{}'::text[]) loop
   if coalesce((storage.foldername(media_path))[1],'') <> new.author_id::text then
    raise exception 'Social media path must belong to the post author';
   end if;
  end loop;
 elsif tg_table_name='social_stories' then
  if coalesce((storage.foldername(new.media_path))[1],'') <> new.author_id::text then
   raise exception 'Social media path must belong to the story author';
  end if;
 end if;
 return new;
end;
$$;
drop trigger if exists social_posts_media_owner_path on public.social_posts;
create trigger social_posts_media_owner_path before insert or update of media_paths,author_id on public.social_posts
for each row execute function public.guard_social_media_owner_path();

create table if not exists public.social_follows (
 id uuid primary key default gen_random_uuid(), follower_id uuid not null references public.social_profiles(id) on delete cascade,
 following_id uuid not null references public.social_profiles(id) on delete cascade,
 status text not null default 'accepted' check(status in ('pending','accepted','rejected')),
 created_at timestamptz not null default now(), unique(follower_id,following_id), check(follower_id<>following_id)
);
create or replace function public.set_social_follow_visibility()
returns trigger language plpgsql security definer set search_path='' as $$
declare target_visibility text;
begin
 select visibility into target_visibility from public.social_profiles where id=new.following_id;
 new.status := case when target_visibility='private' then 'pending' else 'accepted' end;
 return new;
end;
$$;
drop trigger if exists set_social_follow_visibility_trigger on public.social_follows;
create trigger set_social_follow_visibility_trigger before insert on public.social_follows
for each row execute function public.set_social_follow_visibility();


create or replace function public.guard_social_follow_update()
returns trigger language plpgsql security definer set search_path='' as $$
begin
 if old.follower_id is distinct from new.follower_id or old.following_id is distinct from new.following_id
    or old.following_id <> auth.uid() or old.status <> 'pending'
    or new.status not in ('accepted','rejected') then
   raise exception 'Invalid follow request update';
 end if;
 return new;
end;
$$;
drop trigger if exists guard_social_follow_update_trigger on public.social_follows;
create trigger guard_social_follow_update_trigger before update on public.social_follows
for each row execute function public.guard_social_follow_update();

create table if not exists public.social_likes (
 id uuid primary key default gen_random_uuid(), post_id uuid not null references public.social_posts(id) on delete cascade,
 user_id uuid not null references public.social_profiles(id) on delete cascade, created_at timestamptz not null default now(), unique(post_id,user_id)
);
create table if not exists public.social_comments (
 id uuid primary key default gen_random_uuid(), post_id uuid not null references public.social_posts(id) on delete cascade,
 user_id uuid not null references public.social_profiles(id) on delete cascade, parent_id uuid references public.social_comments(id) on delete cascade,
 body text not null check(length(trim(body)) between 1 and 1500), created_at timestamptz not null default now(), updated_at timestamptz not null default now()
);
create table if not exists public.social_saved_posts (
 id uuid primary key default gen_random_uuid(), post_id uuid not null references public.social_posts(id) on delete cascade,
 user_id uuid not null references public.social_profiles(id) on delete cascade, created_at timestamptz not null default now(), unique(post_id,user_id)
);
create table if not exists public.social_stories (
 id uuid primary key default gen_random_uuid(), author_id uuid not null references public.social_profiles(id) on delete cascade,
 media_path text not null, caption text, visibility text not null default 'public' check(visibility in ('public','followers')),
 created_at timestamptz not null default now(), expires_at timestamptz not null default(now()+interval '24 hours')
);
drop trigger if exists social_stories_media_owner_path on public.social_stories;
create trigger social_stories_media_owner_path before insert or update of media_path,author_id on public.social_stories
for each row execute function public.guard_social_media_owner_path();

create table if not exists public.social_blocks (
 id uuid primary key default gen_random_uuid(), blocker_id uuid not null references public.social_profiles(id) on delete cascade,
 blocked_id uuid not null references public.social_profiles(id) on delete cascade, created_at timestamptz not null default now(),
 unique(blocker_id,blocked_id), check(blocker_id<>blocked_id)
);
create table if not exists public.social_reports (
 id uuid primary key default gen_random_uuid(), reporter_id uuid not null references public.social_profiles(id) on delete cascade,
 target_type text not null check(target_type in ('profile','post','comment','story')), target_id uuid not null,
 reason text not null, details text, status text not null default 'open' check(status in ('open','reviewing','resolved','dismissed')),
 created_at timestamptz not null default now()
);

create index if not exists social_posts_feed_idx on public.social_posts(created_at desc) where deleted_at is null;
create index if not exists social_posts_author_idx on public.social_posts(author_id,created_at desc) where deleted_at is null;
create index if not exists social_follows_following_idx on public.social_follows(following_id,status);
create index if not exists social_follows_follower_idx on public.social_follows(follower_id,status);
create index if not exists social_comments_post_idx on public.social_comments(post_id,created_at);
create index if not exists social_stories_expiry_idx on public.social_stories(expires_at);
create index if not exists social_blocks_reverse_idx on public.social_blocks(blocked_id,blocker_id);

alter table public.social_profiles enable row level security;
alter table public.social_posts enable row level security;
alter table public.social_follows enable row level security;
alter table public.social_likes enable row level security;
alter table public.social_comments enable row level security;
alter table public.social_saved_posts enable row level security;
alter table public.social_stories enable row level security;
alter table public.social_blocks enable row level security;
alter table public.social_reports enable row level security;


create or replace function public.protect_social_profile_identity()
returns trigger language plpgsql security definer set search_path='' as $$
declare source_profile public.profiles%rowtype;
begin
 select * into source_profile from public.profiles where id=new.id;
 if found then
  new.display_name := coalesce(source_profile.full_name,'');
  new.avatar_url := source_profile.avatar_url;
  new.role := coalesce(source_profile.role,'customer');
  new.shop_name := source_profile.shop_name;
  new.wilaya := source_profile.wilaya;
 end if;
 new.updated_at := now();
 return new;
end;
$$;
drop trigger if exists protect_social_profile_identity_trigger on public.social_profiles;
create trigger protect_social_profile_identity_trigger before update on public.social_profiles
for each row execute function public.protect_social_profile_identity();

drop policy if exists social_profiles_read on public.social_profiles;
create policy social_profiles_read on public.social_profiles for select to authenticated using(
 not exists(select 1 from public.social_blocks b where
  (b.blocker_id=auth.uid() and b.blocked_id=id) or (b.blocker_id=id and b.blocked_id=auth.uid())) and
 (id=auth.uid() or visibility='public' or exists(select 1 from public.social_follows f where f.follower_id=auth.uid() and f.following_id=id and f.status='accepted'))
);
drop policy if exists social_profiles_update_self on public.social_profiles;
create policy social_profiles_update_self on public.social_profiles for update to authenticated using(id=auth.uid()) with check(id=auth.uid());

drop policy if exists social_posts_read_visible on public.social_posts;
create policy social_posts_read_visible on public.social_posts for select to authenticated using(
 deleted_at is null and not exists(select 1 from public.social_blocks b where
 (b.blocker_id=auth.uid() and b.blocked_id=author_id) or (b.blocker_id=author_id and b.blocked_id=auth.uid())) and
 (author_id=auth.uid() or ((select sp.visibility from public.social_profiles sp where sp.id=author_id)='public' and visibility='public') or (visibility='followers' and exists(select 1 from public.social_follows f where f.follower_id=auth.uid() and f.following_id=author_id and f.status='accepted')))
);
drop policy if exists social_posts_insert_self on public.social_posts;
create policy social_posts_insert_self on public.social_posts for insert to authenticated with check(author_id=auth.uid());
drop policy if exists social_posts_update_self on public.social_posts;
create policy social_posts_update_self on public.social_posts for update to authenticated using(author_id=auth.uid()) with check(author_id=auth.uid());
drop policy if exists social_posts_delete_self on public.social_posts;
create policy social_posts_delete_self on public.social_posts for delete to authenticated using(author_id=auth.uid());

drop policy if exists social_follows_read_participant on public.social_follows;
create policy social_follows_read_participant on public.social_follows for select to authenticated using(follower_id=auth.uid() or following_id=auth.uid());
drop policy if exists social_follows_insert_self on public.social_follows;
create policy social_follows_insert_self on public.social_follows for insert to authenticated with check(
 follower_id=auth.uid() and following_id<>auth.uid() and not exists(select 1 from public.social_blocks b where
 (b.blocker_id=auth.uid() and b.blocked_id=following_id) or (b.blocker_id=following_id and b.blocked_id=auth.uid()))
);
drop policy if exists social_follows_delete_self on public.social_follows;
create policy social_follows_delete_self on public.social_follows for delete to authenticated using(follower_id=auth.uid());
drop policy if exists social_follows_accept_request on public.social_follows;
create policy social_follows_accept_request on public.social_follows for update to authenticated
using(following_id=auth.uid() and status='pending') with check(following_id=auth.uid() and status in ('accepted','rejected'));

drop policy if exists social_likes_read_visible on public.social_likes;
create policy social_likes_read_visible on public.social_likes for select to authenticated using(exists(select 1 from public.social_posts p where p.id=post_id and p.deleted_at is null and
 not exists(select 1 from public.social_blocks b where (b.blocker_id=auth.uid() and b.blocked_id=p.author_id) or (b.blocker_id=p.author_id and b.blocked_id=auth.uid())) and
 (p.author_id=auth.uid() or ((select sp.visibility from public.social_profiles sp where sp.id=p.author_id)='public' and p.visibility='public') or exists(select 1 from public.social_follows f where f.follower_id=auth.uid() and f.following_id=p.author_id and f.status='accepted'))));
drop policy if exists social_likes_insert_self on public.social_likes;
create policy social_likes_insert_self on public.social_likes for insert to authenticated with check(user_id=auth.uid() and exists(select 1 from public.social_posts p where p.id=post_id and p.deleted_at is null and
 not exists(select 1 from public.social_blocks b where (b.blocker_id=auth.uid() and b.blocked_id=p.author_id) or (b.blocker_id=p.author_id and b.blocked_id=auth.uid())) and
 (p.author_id=auth.uid() or ((select sp.visibility from public.social_profiles sp where sp.id=p.author_id)='public' and p.visibility='public') or exists(select 1 from public.social_follows f where f.follower_id=auth.uid() and f.following_id=p.author_id and f.status='accepted'))));
drop policy if exists social_likes_delete_self on public.social_likes;
create policy social_likes_delete_self on public.social_likes for delete to authenticated using(user_id=auth.uid());

drop policy if exists social_comments_read_visible on public.social_comments;
create policy social_comments_read_visible on public.social_comments for select to authenticated using(exists(select 1 from public.social_posts p where p.id=post_id and p.deleted_at is null and
 not exists(select 1 from public.social_blocks b where (b.blocker_id=auth.uid() and b.blocked_id=p.author_id) or (b.blocker_id=p.author_id and b.blocked_id=auth.uid())) and
 (p.author_id=auth.uid() or ((select sp.visibility from public.social_profiles sp where sp.id=p.author_id)='public' and p.visibility='public') or exists(select 1 from public.social_follows f where f.follower_id=auth.uid() and f.following_id=p.author_id and f.status='accepted'))));
drop policy if exists social_comments_insert_self on public.social_comments;
create policy social_comments_insert_self on public.social_comments for insert to authenticated with check(user_id=auth.uid() and exists(select 1 from public.social_posts p where p.id=post_id and p.deleted_at is null and
 not exists(select 1 from public.social_blocks b where (b.blocker_id=auth.uid() and b.blocked_id=p.author_id) or (b.blocker_id=p.author_id and b.blocked_id=auth.uid())) and
 (p.author_id=auth.uid() or ((select sp.visibility from public.social_profiles sp where sp.id=p.author_id)='public' and p.visibility='public') or exists(select 1 from public.social_follows f where f.follower_id=auth.uid() and f.following_id=p.author_id and f.status='accepted'))));
drop policy if exists social_comments_delete_owner on public.social_comments;
create policy social_comments_delete_owner on public.social_comments for delete to authenticated using(user_id=auth.uid() or exists(select 1 from public.social_posts p where p.id=post_id and p.author_id=auth.uid()));

drop policy if exists social_saved_posts_owner on public.social_saved_posts;
create policy social_saved_posts_owner on public.social_saved_posts for all to authenticated using(user_id=auth.uid()) with check(user_id=auth.uid());

drop policy if exists social_stories_read_visible on public.social_stories;
create policy social_stories_read_visible on public.social_stories for select to authenticated using(expires_at>now() and not exists(select 1 from public.social_blocks b where
 (b.blocker_id=auth.uid() and b.blocked_id=author_id) or (b.blocker_id=author_id and b.blocked_id=auth.uid())) and
 (author_id=auth.uid() or ((select sp.visibility from public.social_profiles sp where sp.id=author_id)='public' and visibility='public') or exists(select 1 from public.social_follows f where f.follower_id=auth.uid() and f.following_id=author_id and f.status='accepted')));
drop policy if exists social_stories_owner on public.social_stories;
create policy social_stories_owner on public.social_stories for all to authenticated using(author_id=auth.uid()) with check(author_id=auth.uid());

drop policy if exists social_blocks_owner on public.social_blocks;
create policy social_blocks_owner on public.social_blocks for all to authenticated using(blocker_id=auth.uid()) with check(blocker_id=auth.uid());
drop policy if exists social_blocks_participant_read on public.social_blocks;
create policy social_blocks_participant_read on public.social_blocks for select to authenticated using(blocker_id=auth.uid() or blocked_id=auth.uid());
drop policy if exists social_reports_insert_self on public.social_reports;
create policy social_reports_insert_self on public.social_reports for insert to authenticated with check(reporter_id=auth.uid());
drop policy if exists social_reports_read_self on public.social_reports;
create policy social_reports_read_self on public.social_reports for select to authenticated using(reporter_id=auth.uid());

insert into storage.buckets(id,name,public,file_size_limit,allowed_mime_types)
values('social-media','social-media',false,20971520,array['image/jpeg','image/png','image/webp','image/gif','video/mp4','video/webm']::text[])
on conflict(id) do nothing;
drop policy if exists social_media_upload_owner on storage.objects;
create policy social_media_upload_owner on storage.objects for insert to authenticated with check(bucket_id='social-media' and (storage.foldername(name))[1]=(select auth.uid())::text);
drop policy if exists social_media_read_authorized on storage.objects;
create policy social_media_read_authorized on storage.objects for select to authenticated using(bucket_id='social-media' and (
 (storage.foldername(name))[1]=(select auth.uid())::text or
 exists(select 1 from public.social_posts p where p.media_paths @> array[name] and p.deleted_at is null and
  not exists(select 1 from public.social_blocks b where (b.blocker_id=auth.uid() and b.blocked_id=p.author_id) or (b.blocker_id=p.author_id and b.blocked_id=auth.uid())) and
  (p.author_id=auth.uid() or ((select sp.visibility from public.social_profiles sp where sp.id=p.author_id)='public' and p.visibility='public') or exists(select 1 from public.social_follows f where f.follower_id=auth.uid() and f.following_id=p.author_id and f.status='accepted'))) or
 exists(select 1 from public.social_stories s where s.media_path=name and s.expires_at>now() and
  not exists(select 1 from public.social_blocks b where (b.blocker_id=auth.uid() and b.blocked_id=s.author_id) or (b.blocker_id=s.author_id and b.blocked_id=auth.uid())) and
  (s.author_id=auth.uid() or ((select sp.visibility from public.social_profiles sp where sp.id=s.author_id)='public' and s.visibility='public') or exists(select 1 from public.social_follows f where f.follower_id=auth.uid() and f.following_id=s.author_id and f.status='accepted')))
));
drop policy if exists social_media_delete_owner on storage.objects;
create policy social_media_delete_owner on storage.objects for delete to authenticated using(bucket_id='social-media' and (storage.foldername(name))[1]=(select auth.uid())::text);
