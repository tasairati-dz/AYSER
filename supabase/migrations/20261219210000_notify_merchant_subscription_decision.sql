-- Notify merchants when an AYSER PRO subscription request is approved or rejected.
-- Runs inside the status update transaction (including Telegram admin actions).
create or replace function public.notify_merchant_subscription_decision()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public, pg_temp
as $$
declare
  v_title text;
  v_body text;
  v_type text;
begin
  if old.status is distinct from new.status
     and old.status = 'pending'
     and new.status in ('approved', 'rejected') then
    if new.status = 'approved' then
      v_type := 'subscription_approved';
      v_title := 'تم تفعيل اشتراك AYSER PRO';
      v_body := 'تهانينا! تمت الموافقة على طلبك وتفعيل باقة AYSER PRO. يمكنك الآن الاستفادة من مزايا التاجر والشارة حتى تاريخ انتهاء اشتراكك.';
    else
      v_type := 'subscription_rejected';
      v_title := 'تم رفض طلب اشتراك AYSER PRO';
      v_body := 'تم رفض طلب الاشتراك بعد المراجعة. افتح صفحة الاشتراك للاطلاع على الحالة وإرسال طلب جديد بعد تصحيح البيانات.';
    end if;

    insert into public.app_notifications (user_id, notif_type, title, body, data)
    values (
      new.merchant_id,
      v_type,
      v_title,
      v_body,
      jsonb_build_object(
        'subscription_request_id', new.id,
        'status', new.status,
        'duration_days', new.duration_days,
        'payment_currency', new.payment_currency,
        'payment_amount', new.payment_amount
      )
    );
  end if;
  return new;
end;
$$;

drop trigger if exists subscription_request_decision_notification on public.subscription_requests;
create trigger subscription_request_decision_notification
after update of status on public.subscription_requests
for each row
execute function public.notify_merchant_subscription_decision();

revoke all on function public.notify_merchant_subscription_decision() from public, anon, authenticated;
