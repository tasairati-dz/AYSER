CREATE OR REPLACE FUNCTION public.notify_merchant_on_order_confirmed()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
  v_title text;
  v_body text;
  v_heading text;
  v_api_key text;
BEGIN
  IF (TG_OP = 'INSERT' AND NEW.status = 'accepted')
     OR (TG_OP = 'UPDATE' AND NEW.status = 'accepted' AND OLD.status IS DISTINCT FROM 'accepted') THEN
    SELECT title INTO v_title
    FROM public.quote_requests
    WHERE id = NEW.request_id;

    IF COALESCE(v_title, '') LIKE '[%' THEN
      v_heading := E'\\u0637\\u0644\\u0628 \\u0639\\u0631\\u0636 \\u0633\\u0631\\u064A\\u0639 \\u062C\\u062F\\u064A\\u062F!';
    ELSE
      v_heading := E'\\u0637\\u0644\\u0628 \\u062C\\u062F\\u064A\\u062F \\u0645\\u0624\\u0643\\u062F!';
    END IF;

    v_body := COALESCE(v_title, E'\\u0637\\u0644\\u0628 \\u062C\\u062F\\u064A\\u062F')
              || ' - ' || COALESCE(NEW.total_price::text, '0') || ' DZD';

    SELECT decrypted_secret INTO v_api_key
    FROM vault.decrypted_secrets
    WHERE name = 'ONESIGNAL_REST_API_KEY';

    IF COALESCE(v_api_key, '') = '' THEN
      RAISE EXCEPTION 'OneSignal REST API key is not configured in Supabase Vault';
    END IF;

    PERFORM net.http_post(
      url := 'https://api.onesignal.com/notifications',
      headers := jsonb_build_object(
        'Content-Type', 'application/json',
        'Authorization', 'Key ' || v_api_key
      ),
      body := jsonb_build_object(
        'app_id', '598d034c-3d51-4e39-bf11-ae84a66dc028',
        'include_aliases', jsonb_build_object('external_id', jsonb_build_array(NEW.merchant_id::text)),
        'target_channel', 'push',
        'headings', jsonb_build_object('ar', v_heading, 'en', 'New Confirmed Order - Tasairati DZ'),
        'contents', jsonb_build_object('ar', v_body, 'en', v_body),
        'url', 'https://tasairati-dz.vercel.app/'
      )
    );
  END IF;
  RETURN NEW;
END;
$function$;
