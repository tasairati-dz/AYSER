-- Move the existing OneSignal REST key out of the trigger definition and into Vault.
-- The key is extracted inside PostgreSQL and is never returned to the client/tool output.

do $$
declare
  v_definition text;
  v_api_key text;
  v_secret_id uuid;
begin
  select pg_get_functiondef('public.notify_merchant_on_order_confirmed()'::regprocedure)
    into v_definition;

  v_api_key := substring(
    v_definition from '''Authorization'', ''Key ([^'']+)'''
  );

  if coalesce(v_api_key, '') = '' then
    raise exception 'Could not safely extract the existing OneSignal key; no changes were made';
  end if;

  select id into v_secret_id
  from vault.decrypted_secrets
  where name = 'ONESIGNAL_REST_API_KEY'
  limit 1;

  if v_secret_id is null then
    perform vault.create_secret(
      v_api_key,
      'ONESIGNAL_REST_API_KEY',
      'OneSignal REST API key used by Tasairati order notifications'
    );
  else
    perform vault.update_secret(
      v_secret_id,
      v_api_key,
      'ONESIGNAL_REST_API_KEY',
      'OneSignal REST API key used by Tasairati order notifications'
    );
  end if;
end;
$$;

create or replace function public.notify_merchant_on_order_confirmed()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_title text;
  v_body text;
  v_heading text;
  v_api_key text;
begin
  if (TG_OP = 'INSERT' and NEW.status = 'accepted')
     or (TG_OP = 'UPDATE' and NEW.status = 'accepted'
         and OLD.status is distinct from 'accepted') then

    select decrypted_secret into v_api_key
    from vault.decrypted_secrets
    where name = 'ONESIGNAL_REST_API_KEY'
    order by created_at desc
    limit 1;

    if coalesce(v_api_key, '') = '' then
      raise warning 'OneSignal REST key is missing from Vault; push notification skipped';
      return NEW;
    end if;

    select title into v_title
    from public.quote_requests
    where id = NEW.request_id;

    if coalesce(v_title, '') like '[%' then
      v_heading := 'طلب عرض سريع جديد!';
    else
      v_heading := 'طلب جديد مؤكد!';
    end if;

    v_body := coalesce(v_title, 'طلب جديد') || ' - '
              || coalesce(NEW.total_price::text, '0') || ' DZD';

    perform net.http_post(
      url := 'https://api.onesignal.com/notifications',
      headers := jsonb_build_object(
        'Content-Type', 'application/json',
        'Authorization', 'Key ' || v_api_key
      ),
      body := jsonb_build_object(
        'app_id', '598d034c-3d51-4e39-bf11-ae84a66dc028',
        'include_aliases', jsonb_build_object(
          'external_id', jsonb_build_array(NEW.merchant_id::text)
        ),
        'target_channel', 'push',
        'headings', jsonb_build_object(
          'ar', v_heading,
          'en', 'New Confirmed Order - Tasairati DZ'
        ),
        'contents', jsonb_build_object('ar', v_body, 'en', v_body),
        'url', 'https://tasairati-dz.vercel.app/'
      )
    );
  end if;

  return NEW;
end;
$function$;

-- This function is only a trigger hook, not a client-callable RPC endpoint.
revoke execute on function public.protect_profile_security_fields()
  from public, anon, authenticated;
