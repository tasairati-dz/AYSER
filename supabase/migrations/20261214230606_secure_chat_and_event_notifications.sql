-- Secure customer/merchant chat, private media, and event-driven notifications.
-- Existing legacy public.messages is intentionally left untouched and remains RLS-denied.

create table if not exists public.chat_conversations (
  id uuid primary key default gen_random_uuid(),
  quote_request_id uuid not null references public.quote_requests(id) on delete cascade,
  customer_id uuid not null references public.profiles(id) on delete cascade,
  merchant_id uuid not null references public.profiles(id) on delete cascade,
  customer_name text not null,
  customer_avatar_url text,
  merchant_name text not null,
  merchant_avatar_url text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  last_message_at timestamptz not null default now(),
  constraint chat_conversations_distinct_participants check (customer_id <> merchant_id),
  constraint chat_conversations_request_customer_merchant_key unique (quote_request_id, customer_id, merchant_id)
);

create table if not exists public.chat_messages (
  id uuid primary key default gen_random_uuid(),
  conversation_id uuid not null references public.chat_conversations(id) on delete cascade,
  sender_id uuid not null references public.profiles(id) on delete cascade,
  message_type text not null default 'text' check (message_type in ('text','image','video','audio','system')),
  content text,
  media_path text,
  mime_type text,
  file_size bigint,
  duration_seconds integer,
  created_at timestamptz not null default now(),
  read_at timestamptz,
  constraint chat_messages_content_or_media check (
    (message_type in ('text','system') and coalesce(length(trim(content)),0) > 0)
    or (message_type in ('image','video','audio') and media_path is not null)
  )
);

create index if not exists chat_conversations_customer_recent_idx on public.chat_conversations(customer_id,last_message_at desc);
create index if not exists chat_conversations_merchant_recent_idx on public.chat_conversations(merchant_id,last_message_at desc);
create index if not exists chat_messages_conversation_recent_idx on public.chat_messages(conversation_id,created_at desc);
create index if not exists chat_messages_unread_idx on public.chat_messages(conversation_id,read_at) where read_at is null;

alter table public.chat_conversations enable row level security;
alter table public.chat_messages enable row level security;

drop policy if exists "Chat participants read conversations" on public.chat_conversations;
create policy "Chat participants read conversations" on public.chat_conversations
for select to authenticated
using ((select auth.uid()) = customer_id or (select auth.uid()) = merchant_id);

drop policy if exists "Chat participants read messages" on public.chat_messages;
create policy "Chat participants read messages" on public.chat_messages
for select to authenticated
using (exists (
  select 1 from public.chat_conversations c
  where c.id = chat_messages.conversation_id
    and ((select auth.uid()) = c.customer_id or (select auth.uid()) = c.merchant_id)
));

drop policy if exists "Participants send own chat messages" on public.chat_messages;
create policy "Participants send own chat messages" on public.chat_messages
for insert to authenticated
with check (
  sender_id = (select auth.uid())
  and exists (
    select 1 from public.chat_conversations c
    where c.id = chat_messages.conversation_id
      and ((select auth.uid()) = c.customer_id or (select auth.uid()) = c.merchant_id)
  )
);

drop policy if exists "Recipients mark messages read" on public.chat_messages;
create policy "Recipients mark messages read" on public.chat_messages
for update to authenticated
using (
  sender_id <> (select auth.uid())
  and exists (
    select 1 from public.chat_conversations c
    where c.id = chat_messages.conversation_id
      and ((select auth.uid()) = c.customer_id or (select auth.uid()) = c.merchant_id)
  )
)
with check (
  sender_id <> (select auth.uid())
  and exists (
    select 1 from public.chat_conversations c
    where c.id = chat_messages.conversation_id
      and ((select auth.uid()) = c.customer_id or (select auth.uid()) = c.merchant_id)
  )
);

revoke all on public.chat_conversations from anon, authenticated;
revoke all on public.chat_messages from anon, authenticated;
grant select on public.chat_conversations to authenticated;
grant select, insert on public.chat_messages to authenticated;
grant update (read_at) on public.chat_messages to authenticated;

create or replace function public.open_order_conversation(p_request_id uuid, p_merchant_id uuid)
returns uuid
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_uid uuid := auth.uid();
  v_customer_id uuid;
  v_merchant_id uuid;
  v_customer_name text;
  v_customer_avatar text;
  v_merchant_name text;
  v_merchant_avatar text;
  v_conversation_id uuid;
begin
  if v_uid is null then raise exception 'Authentication required'; end if;

  select q.customer_id, o.merchant_id into v_customer_id, v_merchant_id
  from public.quote_requests q
  join public.quote_offers o on o.request_id = q.id
  where q.id = p_request_id
    and o.merchant_id = p_merchant_id
    and q.customer_id <> o.merchant_id
    and (q.customer_id = v_uid or o.merchant_id = v_uid)
  order by case when o.status in ('accepted','selected') then 0 else 1 end, o.created_at desc
  limit 1;

  if v_customer_id is null or v_merchant_id is null then
    raise exception 'Conversation is not allowed for this request and merchant';
  end if;

  select coalesce(nullif(trim(full_name),''), nullif(trim(name),''), 'زبون'), avatar_url
    into v_customer_name, v_customer_avatar
  from public.profiles where id = v_customer_id;

  select coalesce(nullif(trim(shop_name),''), nullif(trim(full_name),''), 'تاجر'), avatar_url
    into v_merchant_name, v_merchant_avatar
  from public.profiles where id = v_merchant_id;

  insert into public.chat_conversations (
    quote_request_id, customer_id, merchant_id,
    customer_name, customer_avatar_url, merchant_name, merchant_avatar_url
  )
  values (
    p_request_id, v_customer_id, v_merchant_id,
    coalesce(v_customer_name,'زبون'), v_customer_avatar,
    coalesce(v_merchant_name,'تاجر'), v_merchant_avatar
  )
  on conflict (quote_request_id, customer_id, merchant_id)
  do update set
    customer_name = excluded.customer_name,
    customer_avatar_url = excluded.customer_avatar_url,
    merchant_name = excluded.merchant_name,
    merchant_avatar_url = excluded.merchant_avatar_url,
    updated_at = now()
  returning id into v_conversation_id;

  return v_conversation_id;
end;
$$;

revoke all on function public.open_order_conversation(uuid,uuid) from public, anon;
grant execute on function public.open_order_conversation(uuid,uuid) to authenticated;

create or replace function public.mark_chat_messages_read(p_conversation_id uuid)
returns integer
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_uid uuid := auth.uid();
  v_count integer;
begin
  if v_uid is null then raise exception 'Authentication required'; end if;
  if not exists (
    select 1 from public.chat_conversations c
    where c.id = p_conversation_id
      and (c.customer_id = v_uid or c.merchant_id = v_uid)
  ) then raise exception 'Not a conversation participant'; end if;

  update public.chat_messages set read_at = now()
  where conversation_id = p_conversation_id and sender_id <> v_uid and read_at is null;
  get diagnostics v_count = row_count;
  return v_count;
end;
$$;

revoke all on function public.mark_chat_messages_read(uuid) from public, anon;
grant execute on function public.mark_chat_messages_read(uuid) to authenticated;

create or replace function public.touch_chat_conversation()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  update public.chat_conversations
  set last_message_at = new.created_at, updated_at = now()
  where id = new.conversation_id;
  return new;
end;
$$;

drop trigger if exists trg_touch_chat_conversation on public.chat_messages;
create trigger trg_touch_chat_conversation
after insert on public.chat_messages
for each row execute function public.touch_chat_conversation();

alter table public.app_notifications
  add column if not exists data jsonb not null default '{}'::jsonb,
  add column if not exists image_url text;

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values (
  'chat-media','chat-media',false,52428800,
  array['image/jpeg','image/png','image/webp','image/gif','video/mp4','video/webm','audio/webm','audio/ogg','audio/mp4','audio/mpeg','audio/wav']::text[]
)
on conflict (id) do update
set public = false, file_size_limit = excluded.file_size_limit,
    allowed_mime_types = excluded.allowed_mime_types;

drop policy if exists "Chat participants read media" on storage.objects;
create policy "Chat participants read media" on storage.objects
for select to authenticated
using (
  bucket_id = 'chat-media'
  and exists (
    select 1 from public.chat_conversations c
    where c.id::text = (storage.foldername(name))[1]
      and (c.customer_id = (select auth.uid()) or c.merchant_id = (select auth.uid()))
  )
);

drop policy if exists "Chat participants upload own media" on storage.objects;
create policy "Chat participants upload own media" on storage.objects
for insert to authenticated
with check (
  bucket_id = 'chat-media'
  and (storage.foldername(name))[2] = (select auth.uid())::text
  and exists (
    select 1 from public.chat_conversations c
    where c.id::text = (storage.foldername(name))[1]
      and (c.customer_id = (select auth.uid()) or c.merchant_id = (select auth.uid()))
  )
);

drop policy if exists "Users delete own chat media" on storage.objects;
create policy "Users delete own chat media" on storage.objects
for delete to authenticated
using (
  bucket_id = 'chat-media'
  and (storage.foldername(name))[2] = (select auth.uid())::text
  and exists (
    select 1 from public.chat_conversations c
    where c.id::text = (storage.foldername(name))[1]
      and (c.customer_id = (select auth.uid()) or c.merchant_id = (select auth.uid()))
  )
);

create or replace function public.notify_tasairati_event()
returns trigger
language plpgsql
security definer
set search_path = public, vault, net, pg_temp
as $$
declare
  v_recipient_ids uuid[] := array[]::uuid[];
  v_recipient uuid;
  v_sender_id uuid;
  v_customer_id uuid;
  v_merchant_id uuid;
  v_sender_name text;
  v_avatar text;
  v_title text;
  v_body text;
  v_type text;
  v_data jsonb := '{}'::jsonb;
  v_url text := 'https://tasairati-dz.vercel.app/';
  v_api_key text;
  v_external_ids text[];
  v_payload jsonb;
  v_request_title text;
begin
  if tg_table_name = 'chat_messages' and tg_op = 'INSERT' then
    select c.customer_id, c.merchant_id into v_customer_id, v_merchant_id
    from public.chat_conversations c where c.id = new.conversation_id;

    v_recipient := case when v_customer_id = new.sender_id then v_merchant_id else v_customer_id end;
    if v_recipient is not null then v_recipient_ids := array[v_recipient]; end if;

    v_sender_id := new.sender_id;
    select coalesce(nullif(trim(full_name),''), nullif(trim(name),''), 'مستخدم'), avatar_url
      into v_sender_name, v_avatar from public.profiles where id = v_sender_id;

    v_title := coalesce(v_sender_name,'مستخدم');
    v_body := case new.message_type
      when 'image' then '📷 صورة'
      when 'video' then '🎬 فيديو'
      when 'audio' then '🎤 رسالة صوتية'
      else left(coalesce(new.content,''),160)
    end;
    v_type := 'chat_message';
    v_data := jsonb_build_object('tab','chat','conversation_id',new.conversation_id,'message_id',new.id);
    v_url := 'https://tasairati-dz.vercel.app/?tab=chat&conversation_id=' || new.conversation_id::text;

  elsif tg_table_name = 'quote_requests' then
    if tg_op = 'INSERT' and new.status = 'open' then
      select coalesce(array_agg(p.id),array[]::uuid[]) into v_recipient_ids
      from public.profiles p
      where p.role = 'merchant' and p.wilaya = new.wilaya
        and (p.category is null or p.category = new.category);

      v_title := 'طلب تسعيرة جديد';
      v_body := left(coalesce(new.title,'طلب جديد') || ' — ' || coalesce(new.wilaya,''),160);
      v_type := 'new_request';
      v_data := jsonb_build_object('tab','home','request_id',new.id);
      v_url := 'https://tasairati-dz.vercel.app/?tab=home&request_id=' || new.id::text;

    elsif tg_op = 'UPDATE' and new.status = 'delivered' and old.status is distinct from 'delivered' then
      v_recipient_ids := array[new.customer_id];
      v_title := 'تم تسليم طلبك';
      v_body := 'تم تأكيد تسليم طلبك: ' || left(coalesce(new.title,'طلبك'),120);
      v_type := 'order_delivered';
      v_data := jsonb_build_object('tab','orders','request_id',new.id);
      v_url := 'https://tasairati-dz.vercel.app/?tab=orders&request_id=' || new.id::text;
      select p.avatar_url into v_avatar
      from public.quote_offers o join public.profiles p on p.id = o.merchant_id
      where o.request_id = new.id and o.status in ('accepted','selected')
      order by o.created_at desc limit 1;
    end if;

  elsif tg_table_name = 'quote_offers' then
    if tg_op = 'INSERT' and new.status = 'pending' then
      select customer_id, title into v_recipient, v_request_title
      from public.quote_requests where id = new.request_id;
      if v_recipient is not null then v_recipient_ids := array[v_recipient]; end if;
      select coalesce(nullif(trim(shop_name),''),nullif(trim(full_name),''),'تاجر'), avatar_url
        into v_sender_name, v_avatar from public.profiles where id = new.merchant_id;
      v_title := coalesce(v_sender_name,'تاجر') || ' أرسل عرض سعر';
      v_body := coalesce(v_request_title,'طلبك') || ' — ' || coalesce(new.total_price::text,'0') || ' دج';
      v_type := 'new_offer';
      v_data := jsonb_build_object('tab','orders','request_id',new.request_id,'offer_id',new.id);
      v_url := 'https://tasairati-dz.vercel.app/?tab=orders&request_id=' || new.request_id::text;

    elsif tg_op = 'UPDATE' and new.status in ('accepted','selected') and old.status is distinct from new.status then
      select customer_id, title into v_recipient, v_request_title
      from public.quote_requests where id = new.request_id;
      if v_recipient is not null then v_recipient_ids := array[new.merchant_id]; end if;
      select coalesce(nullif(trim(full_name),''),nullif(trim(name),''),'زبون'), avatar_url
        into v_sender_name, v_avatar from public.profiles where id = v_recipient;
      v_title := 'تم قبول عرضك';
      v_body := coalesce(v_request_title,'طلبك') || ' — أكد الزبون العرض';
      v_type := 'offer_accepted';
      v_data := jsonb_build_object('tab','history','request_id',new.request_id,'offer_id',new.id);
      v_url := 'https://tasairati-dz.vercel.app/?tab=history&request_id=' || new.request_id::text;
    end if;
  end if;

  foreach v_recipient in array coalesce(v_recipient_ids,array[]::uuid[]) loop
    if v_recipient is not null and v_recipient <> coalesce(v_sender_id,'00000000-0000-0000-0000-000000000000'::uuid) then
      insert into public.app_notifications(user_id,notif_type,title,body,data,image_url)
      values (v_recipient,v_type,coalesce(v_title,'تسعيرتي DZ'),coalesce(v_body,''),v_data,v_avatar);
    end if;
  end loop;

  if cardinality(coalesce(v_recipient_ids,array[]::uuid[])) > 0 and v_type is not null then
    select array_agg(distinct x::text) into v_external_ids
    from unnest(v_recipient_ids) as t(x) where x is not null;

    begin
      select decrypted_secret into v_api_key
      from vault.decrypted_secrets where name = 'ONESIGNAL_REST_API_KEY' limit 1;

      if coalesce(v_api_key,'') <> '' and cardinality(coalesce(v_external_ids,array[]::text[])) > 0 then
        v_payload := jsonb_build_object(
          'app_id','598d034c-3d51-4e39-bf11-ae84a66dc028',
          'include_aliases',jsonb_build_object('external_id',to_jsonb(v_external_ids)),
          'target_channel','push',
          'headings',jsonb_build_object('ar',coalesce(v_title,'تسعيرتي DZ'),'en',coalesce(v_title,'Tasairati DZ')),
          'contents',jsonb_build_object('ar',coalesce(v_body,''),'en',coalesce(v_body,'')),
          'url',v_url,'data',v_data,
          'chrome_web_icon',v_avatar,'large_icon',v_avatar
        );
        perform net.http_post(
          url := 'https://api.onesignal.com/notifications',
          headers := jsonb_build_object('Content-Type','application/json','Authorization','Key ' || v_api_key),
          body := v_payload
        );
      end if;
    exception when others then
      raise warning 'Tasairati push notification failed: %', sqlerrm;
    end;
  end if;
  return new;
end;
$$;

revoke all on function public.notify_tasairati_event() from public, anon, authenticated;

drop trigger if exists trg_notify_merchant_order_confirmed on public.quote_offers;
drop trigger if exists trg_notify_quote_request_events on public.quote_requests;
drop trigger if exists trg_notify_quote_offer_events on public.quote_offers;
drop trigger if exists trg_notify_chat_message_events on public.chat_messages;

create trigger trg_notify_quote_request_events
after insert or update of status on public.quote_requests
for each row execute function public.notify_tasairati_event();

create trigger trg_notify_quote_offer_events
after insert or update of status on public.quote_offers
for each row execute function public.notify_tasairati_event();

create trigger trg_notify_chat_message_events
after insert on public.chat_messages
for each row execute function public.notify_tasairati_event();

do $$
begin
  if not exists (select 1 from pg_publication_tables where pubname='supabase_realtime' and schemaname='public' and tablename='chat_messages') then
    alter publication supabase_realtime add table public.chat_messages;
  end if;
  if not exists (select 1 from pg_publication_tables where pubname='supabase_realtime' and schemaname='public' and tablename='chat_conversations') then
    alter publication supabase_realtime add table public.chat_conversations;
  end if;
end $$;
