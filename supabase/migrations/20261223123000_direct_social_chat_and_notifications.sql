-- Enable profile-to-profile direct chat between customer and merchant accounts.
alter table public.chat_conversations alter column quote_request_id drop not null;
create unique index if not exists chat_direct_pair_unique
  on public.chat_conversations(customer_id, merchant_id)
  where quote_request_id is null;

create or replace function public.get_or_create_direct_chat_conversation(p_peer_id uuid)
returns uuid
language plpgsql
security definer
set search_path = public, private, pg_temp
as $$
declare
  v_uid uuid := auth.uid();
  v_me record;
  v_peer record;
  v_customer_id uuid;
  v_merchant_id uuid;
  v_customer_name text;
  v_customer_avatar text;
  v_merchant_name text;
  v_merchant_avatar text;
  v_id uuid;
begin
  if v_uid is null then raise exception 'Authentication required'; end if;
  if p_peer_id is null or p_peer_id = v_uid then raise exception 'Invalid chat participant'; end if;

  select id, role, coalesce(nullif(trim(full_name),''),nullif(trim(name),''),'مستخدم') as display_name,
         coalesce(nullif(trim(shop_name),''),nullif(trim(full_name),''),'متجر') as shop_display,
         avatar_url
    into v_me from public.profiles where id = v_uid;
  select id, role, coalesce(nullif(trim(full_name),''),nullif(trim(name),''),'مستخدم') as display_name,
         coalesce(nullif(trim(shop_name),''),nullif(trim(full_name),''),'متجر') as shop_display,
         avatar_url
    into v_peer from public.profiles where id = p_peer_id;
  if not found then raise exception 'Profile not found'; end if;

  if exists (
    select 1 from public.chat_user_blocks b
    where (b.blocker_id = v_uid and b.blocked_id = p_peer_id)
       or (b.blocker_id = p_peer_id and b.blocked_id = v_uid)
  ) then raise exception 'Chat is unavailable because one account has blocked the other'; end if;

  if v_me.role = 'customer' and v_peer.role = 'merchant' then
    v_customer_id := v_uid; v_merchant_id := p_peer_id;
    v_customer_name := v_me.display_name; v_customer_avatar := v_me.avatar_url;
    v_merchant_name := v_peer.shop_display; v_merchant_avatar := v_peer.avatar_url;
  elsif v_me.role = 'merchant' and v_peer.role = 'customer' then
    v_customer_id := p_peer_id; v_merchant_id := v_uid;
    v_customer_name := v_peer.display_name; v_customer_avatar := v_peer.avatar_url;
    v_merchant_name := v_me.shop_display; v_merchant_avatar := v_me.avatar_url;
  else
    raise exception 'Direct chat is available between customer and merchant accounts';
  end if;

  insert into public.chat_conversations(
    quote_request_id, customer_id, merchant_id,
    customer_name, customer_avatar_url, merchant_name, merchant_avatar_url
  ) values (
    null, v_customer_id, v_merchant_id,
    v_customer_name, v_customer_avatar, v_merchant_name, v_merchant_avatar
  )
  on conflict (customer_id, merchant_id) where quote_request_id is null
  do update set
    customer_name = excluded.customer_name,
    customer_avatar_url = excluded.customer_avatar_url,
    merchant_name = excluded.merchant_name,
    merchant_avatar_url = excluded.merchant_avatar_url,
    updated_at = now()
  returning id into v_id;

  return v_id;
end;
$$;

revoke all on function public.get_or_create_direct_chat_conversation(uuid) from public, anon;
grant execute on function public.get_or_create_direct_chat_conversation(uuid) to authenticated;

-- Notify profile owners about likes, comments, follow requests, and accepted follows.
create or replace function public.notify_social_event()
returns trigger
language plpgsql
security definer
set search_path = public, vault, net, pg_temp
as $$
declare
  v_actor uuid;
  v_recipient uuid;
  v_post_id uuid;
  v_actor_name text;
  v_avatar text;
  v_title text;
  v_body text;
  v_type text;
  v_api_key text;
  v_payload jsonb;
  v_url text := 'https://ayser-dz.vercel.app/?tab=community';
begin
  if tg_table_name = 'social_likes' then
    v_actor := new.user_id;
    v_post_id := new.post_id;
    select author_id into v_recipient from public.social_posts where id = v_post_id;
    v_type := 'social_like';
    v_body := 'أعجب بمنشورك.';
  elsif tg_table_name = 'social_comments' then
    v_actor := new.user_id;
    v_post_id := new.post_id;
    select author_id into v_recipient from public.social_posts where id = v_post_id;
    v_type := 'social_comment';
    v_body := 'علّق على منشورك: ' || left(coalesce(new.body,''),120);
  elsif tg_table_name = 'social_follows' and tg_op = 'INSERT' then
    v_actor := new.follower_id;
    v_recipient := new.following_id;
    v_type := case when new.status = 'pending' then 'social_follow_request' else 'social_follow' end;
    v_body := case when new.status = 'pending' then 'أرسل إليك طلب متابعة.' else 'بدأ بمتابعتك.' end;
  elsif tg_table_name = 'social_follows' and tg_op = 'UPDATE'
        and new.status = 'accepted' and old.status is distinct from 'accepted' then
    v_actor := new.following_id;
    v_recipient := new.follower_id;
    v_type := 'social_follow_accepted';
    v_body := 'قبل طلب متابعتك.';
  end if;

  if v_recipient is null or v_actor is null or v_recipient = v_actor then return new; end if;
  select coalesce(nullif(trim(full_name),''),nullif(trim(name),''),'عضو أيسر'), avatar_url
    into v_actor_name, v_avatar from public.profiles where id = v_actor;
  v_title := coalesce(v_actor_name,'عضو أيسر');

  insert into public.app_notifications(user_id,notif_type,title,body,data,image_url)
  values (
    v_recipient, v_type, v_title, coalesce(v_body,''),
    jsonb_build_object('tab','community','post_id',v_post_id,'profile_id',v_actor),
    v_avatar
  );

  begin
    select decrypted_secret into v_api_key
      from vault.decrypted_secrets where name = 'ONESIGNAL_REST_API_KEY' limit 1;
    if coalesce(v_api_key,'') <> '' then
      v_payload := jsonb_build_object(
        'app_id','598d034c-3d51-4e39-bf11-ae84a66dc028',
        'target_channel','push',
        'include_aliases',jsonb_build_object('external_id',jsonb_build_array(v_recipient::text)),
        'headings',jsonb_build_object('ar',v_title,'en',v_title),
        'contents',jsonb_build_object('ar',coalesce(v_body,''),'en',coalesce(v_body,'')),
        'url',v_url,
        'data',jsonb_build_object('type',v_type,'tab','community','post_id',v_post_id,'profile_id',v_actor),
        'chrome_web_icon','https://ayser-dz.vercel.app/ayser-brand.webp'
      );
      perform net.http_post(
        url := 'https://api.onesignal.com/notifications',
        headers := jsonb_build_object('Content-Type','application/json','Authorization','Key ' || v_api_key),
        body := v_payload
      );
    end if;
  exception when others then
    raise warning 'AYSER social push failed: %', sqlerrm;
  end;
  return new;
end;
$$;

drop trigger if exists trg_notify_social_likes on public.social_likes;
create trigger trg_notify_social_likes after insert on public.social_likes
for each row execute function public.notify_social_event();

drop trigger if exists trg_notify_social_comments on public.social_comments;
create trigger trg_notify_social_comments after insert on public.social_comments
for each row execute function public.notify_social_event();

drop trigger if exists trg_notify_social_follows_insert on public.social_follows;
create trigger trg_notify_social_follows_insert after insert on public.social_follows
for each row execute function public.notify_social_event();

drop trigger if exists trg_notify_social_follows_update on public.social_follows;
create trigger trg_notify_social_follows_update after update of status on public.social_follows
for each row execute function public.notify_social_event();
