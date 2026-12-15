create or replace function public.notify_tasairati_incoming_voice_call()
returns trigger
language plpgsql
security definer
set search_path = public, vault, net, pg_temp
as $$
declare
  v_api_key text;
  v_caller_name text;
  v_avatar text;
  v_payload jsonb;
  v_url text;
begin
  if new.status <> 'ringing' then return new; end if;

  select coalesce(nullif(trim(full_name),''), nullif(trim(name),''), 'مستخدم'), avatar_url
    into v_caller_name, v_avatar
  from public.profiles where id = new.caller_id;

  v_url := 'https://tasairati-dz.vercel.app/?tab=chat&conversation_id=' ||
    new.conversation_id::text || '&voice_call_id=' || new.id::text;

  insert into public.app_notifications(user_id, notif_type, title, body, data, image_url)
  values (
    new.callee_id,
    'incoming_voice_call',
    coalesce(v_caller_name,'مستخدم'),
    '📞 مكالمة صوتية واردة',
    jsonb_build_object('tab','chat','conversation_id',new.conversation_id,'voice_call_id',new.id),
    v_avatar
  );

  begin
    select decrypted_secret into v_api_key
    from vault.decrypted_secrets
    where name = 'ONESIGNAL_REST_API_KEY'
    limit 1;

    if coalesce(v_api_key,'') <> '' then
      v_payload := jsonb_build_object(
        'app_id','598d034c-3d51-4e39-bf11-ae84a66dc028',
        'include_aliases',jsonb_build_object('external_id',jsonb_build_array(new.callee_id::text)),
        'target_channel','push',
        'headings',jsonb_build_object('ar','مكالمة صوتية واردة','en','Incoming voice call'),
        'contents',jsonb_build_object('ar',coalesce(v_caller_name,'مستخدم') || ' يتصل بك','en',coalesce(v_caller_name,'A user') || ' is calling you'),
        'url',v_url,
        'data',jsonb_build_object('type','incoming_voice_call','tab','chat','conversation_id',new.conversation_id,'voice_call_id',new.id),
        'chrome_web_icon',v_avatar,
        'large_icon',v_avatar
      );
      perform net.http_post(
        url := 'https://api.onesignal.com/notifications',
        headers := jsonb_build_object('Content-Type','application/json','Authorization','Key ' || v_api_key),
        body := v_payload
      );
    end if;
  exception when others then
    raise warning 'Tasairati incoming voice call push failed: %', sqlerrm;
  end;

  return new;
end;
$$;

revoke all on function public.notify_tasairati_incoming_voice_call() from public, anon, authenticated;

drop trigger if exists trg_notify_incoming_voice_call on public.voice_calls;
create trigger trg_notify_incoming_voice_call
after insert on public.voice_calls
for each row execute function public.notify_tasairati_incoming_voice_call();
