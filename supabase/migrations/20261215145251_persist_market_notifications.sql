-- Persist and push local marketplace announcements for users in the same wilaya.
create or replace function public.notify_tasairati_market_event()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public, vault, net, pg_temp
as $$
declare
  v_recipient_ids uuid[] := array[]::uuid[];
  v_external_ids text[];
  v_title text;
  v_body text;
  v_type text;
  v_data jsonb;
  v_url text;
  v_api_key text;
  v_payload jsonb;
  v_sender_id uuid;
  v_wilaya text;
begin
  if tg_table_name = 'daily_market_ads' then
    if coalesce(new.is_sold, false) or coalesce(new.status, 'active') not in ('active','published','open') then
      return new;
    end if;
    v_sender_id := new.user_id;
    v_wilaya := new.wilaya;
    select coalesce(array_agg(p.id),array[]::uuid[]) into v_recipient_ids
    from public.profiles p
    where p.wilaya = v_wilaya
      and p.id <> coalesce(v_sender_id,'00000000-0000-0000-0000-000000000000'::uuid);
    v_title := 'إعلان جديد في السوق اليومي';
    v_body := left(coalesce(new.title,'غرض جديد') || ' — ' || coalesce(new.price::text,'0') || ' دج • ' || coalesce(new.wilaya,''),160);
    v_type := 'market_ad';
    v_data := jsonb_build_object('tab','market','ad_id',new.id);
    v_url := 'https://tasairati-dz.vercel.app/?tab=market&ad_id=' || new.id::text;
  elsif tg_table_name = 'flash_deals' then
    if coalesce(new.is_active,true) = false or (new.expires_at is not null and new.expires_at <= now()) then
      return new;
    end if;
    v_sender_id := new.merchant_id;
    v_wilaya := new.wilaya;
    select coalesce(array_agg(p.id),array[]::uuid[]) into v_recipient_ids
    from public.profiles p
    where p.role = 'customer'
      and p.wilaya = v_wilaya
      and p.id <> coalesce(v_sender_id,'00000000-0000-0000-0000-000000000000'::uuid);
    v_title := 'عرض سريع جديد في ولايتك';
    v_body := left(coalesce(new.title,'عرض جديد') || ' — ' || coalesce(coalesce(new.deal_price,new.price)::text,'0') || ' دج',160);
    v_type := 'flash_deal';
    v_data := jsonb_build_object('tab','deals','deal_id',new.id);
    v_url := 'https://tasairati-dz.vercel.app/?tab=deals&deal_id=' || new.id::text;
  else
    return new;
  end if;

  if cardinality(coalesce(v_recipient_ids,array[]::uuid[])) = 0 then
    return new;
  end if;

  insert into public.app_notifications(user_id,notif_type,title,body,data,image_url)
  select recipient_id,v_type,v_title,v_body,v_data,
         case when tg_table_name='daily_market_ads' then new.image_url else new.image_url end
  from unnest(v_recipient_ids) as recipients(recipient_id)
  where recipient_id is not null;

  begin
    select decrypted_secret into v_api_key
    from vault.decrypted_secrets
    where name = 'ONESIGNAL_REST_API_KEY'
    limit 1;

    if coalesce(v_api_key,'') <> '' then
      select array_agg(distinct x::text) into v_external_ids
      from unnest(v_recipient_ids) as t(x)
      where x is not null;

      if cardinality(coalesce(v_external_ids,array[]::text[])) > 0 then
        v_payload := jsonb_build_object(
          'app_id','598d034c-3d51-4e39-bf11-ae84a66dc028',
          'include_aliases',jsonb_build_object('external_id',to_jsonb(v_external_ids)),
          'target_channel','push',
          'headings',jsonb_build_object('ar',v_title,'en',v_title),
          'contents',jsonb_build_object('ar',v_body,'en',v_body),
          'url',v_url,
          'data',v_data
        );
        perform net.http_post(
          url := 'https://api.onesignal.com/notifications',
          headers := jsonb_build_object('Content-Type','application/json','Authorization','Key ' || v_api_key),
          body := v_payload
        );
      end if;
    end if;
  exception when others then
    raise warning 'Tasairati market push notification failed: %', sqlerrm;
  end;
  return new;
end;
$$;

drop trigger if exists trg_notify_daily_market_ad on public.daily_market_ads;
create trigger trg_notify_daily_market_ad
after insert on public.daily_market_ads
for each row execute function public.notify_tasairati_market_event();

drop trigger if exists trg_notify_flash_deal on public.flash_deals;
create trigger trg_notify_flash_deal
after insert on public.flash_deals
for each row execute function public.notify_tasairati_market_event();
