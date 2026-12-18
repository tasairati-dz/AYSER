create or replace function public.merchant_get_transactions(p_pin text)
returns jsonb
language plpgsql
set search_path to 'pg_catalog', 'public', 'private'
as $function$
declare
  v_uid uuid := auth.uid();
begin
  if v_uid is null then raise exception 'Authentication required'; end if;
  if not exists (
    select 1 from public.profiles p
    where p.id = v_uid and p.role = 'merchant'
      and p.is_pro = true
      and (p.pro_expires_at is null or p.pro_expires_at > now())
  ) then
    return jsonb_build_object('authorized', false, 'pro_required', true);
  end if;
  return private.merchant_get_transactions_impl(p_pin);
end;
$function$;

create or replace function public.merchant_set_profit_pin(p_new_pin text, p_current_pin text default null)
returns jsonb
language plpgsql
set search_path to 'pg_catalog', 'public', 'private'
as $function$
declare
  v_uid uuid := auth.uid();
begin
  if v_uid is null then raise exception 'Authentication required'; end if;
  if not exists (
    select 1 from public.profiles p
    where p.id = v_uid and p.role = 'merchant'
      and p.is_pro = true
      and (p.pro_expires_at is null or p.pro_expires_at > now())
  ) then
    return jsonb_build_object('success', false, 'pro_required', true);
  end if;
  return private.merchant_set_profit_pin_impl(p_new_pin, p_current_pin);
end;
$function$;