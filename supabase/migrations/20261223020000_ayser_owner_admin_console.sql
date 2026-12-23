-- AYSER private owner console: server-side allowlist, guarded RPCs and audit trail.
create schema if not exists private;
create table if not exists private.ayser_owner_access (
  user_id uuid primary key references auth.users(id) on delete cascade,
  active boolean not null default true,
  granted_at timestamptz not null default now(),
  granted_by uuid references auth.users(id) on delete set null,
  note text
);
alter table private.ayser_owner_access enable row level security;
revoke all on private.ayser_owner_access from public, anon, authenticated, service_role;
create table if not exists private.ayser_owner_audit_log (
  id bigint generated always as identity primary key,
  actor_id uuid not null references auth.users(id),
  action text not null,
  target_user_id uuid,
  target_record_id text,
  details jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);
alter table private.ayser_owner_audit_log enable row level security;
revoke all on private.ayser_owner_audit_log from public, anon, authenticated, service_role;
grant usage on schema private to authenticated;
create or replace function private.is_ayser_owner()
returns boolean language sql stable security definer set search_path = ''
as $$ select exists (select 1 from private.ayser_owner_access a where a.user_id=(select auth.uid()) and a.active=true); $$;
revoke all on function private.is_ayser_owner() from public, anon;
grant execute on function private.is_ayser_owner() to authenticated;
create or replace function public.ayser_owner_check()
returns boolean language plpgsql security definer set search_path = ''
as $$ begin if auth.uid() is null then return false; end if; return private.is_ayser_owner(); end; $$;
revoke all on function public.ayser_owner_check() from public, anon;
grant execute on function public.ayser_owner_check() to authenticated;
create or replace function private.ayser_owner_audit(p_action text,p_target_user_id uuid default null,p_target_record_id text default null,p_details jsonb default '{}'::jsonb)
returns void language plpgsql security definer set search_path = ''
as $$ begin
 if not private.is_ayser_owner() then raise exception 'Owner access required'; end if;
 insert into private.ayser_owner_audit_log(actor_id,action,target_user_id,target_record_id,details)
 values(auth.uid(),left(coalesce(p_action,'unknown'),80),p_target_user_id,left(p_target_record_id,160),coalesce(p_details,'{}'::jsonb));
end; $$;
revoke all on function private.ayser_owner_audit(text,uuid,text,jsonb) from public,anon,authenticated;
create or replace function public.ayser_owner_dashboard()
returns jsonb language plpgsql security definer set search_path = ''
as $$ declare v jsonb; begin
 if not private.is_ayser_owner() then raise exception 'Owner access required'; end if;
 select jsonb_build_object(
 'users_total',(select count(*) from public.profiles),
 'customers_total',(select count(*) from public.profiles where role='customer'),
 'merchants_total',(select count(*) from public.profiles where role='merchant'),
 'orders_total',(select count(*) from public.orders),
 'orders_pending',(select count(*) from public.orders where status not in ('delivered','cancelled','rejected')),
 'pro_active',(select count(*) from public.profiles where role='merchant' and is_pro=true and (pro_expires_at is null or pro_expires_at>now())),
 'subscriptions_pending',(select count(*) from public.subscription_requests where status='pending'),
 'reports_open',(select count(*) from public.user_reports where status in ('received','under_review')),
 'social_posts_total',(select count(*) from public.social_posts),
 'recent_users',coalesce((select jsonb_agg(x) from (select id,full_name,role,shop_name,wilaya,account_status,created_at from public.profiles order by created_at desc nulls last limit 8) x),'[]'::jsonb),
 'pending_subscriptions',coalesce((select jsonb_agg(x) from (select id,merchant_id,merchant_name,phone,receipt_url,status,created_at,payment_currency,payment_amount,duration_days from public.subscription_requests where status='pending' order by created_at asc limit 30) x),'[]'::jsonb),
 'open_reports',coalesce((select jsonb_agg(x) from (select id,reference_code,reporter_id,target_type,target_reference,category,details,evidence_urls,status,created_at from public.user_reports where status in ('received','under_review') order by created_at asc limit 30) x),'[]'::jsonb),
 'audit_recent',coalesce((select jsonb_agg(x) from (select id,action,target_user_id,target_record_id,details,created_at from private.ayser_owner_audit_log order by created_at desc limit 15) x),'[]'::jsonb)
 ) into v; return v;
end; $$;
revoke all on function public.ayser_owner_dashboard() from public,anon;
grant execute on function public.ayser_owner_dashboard() to authenticated;
create or replace function public.ayser_owner_list_users(p_search text default null,p_limit integer default 50)
returns jsonb language plpgsql security definer set search_path = ''
as $$ declare v jsonb; begin
 if not private.is_ayser_owner() then raise exception 'Owner access required'; end if;
 select coalesce(jsonb_agg(x),'[]'::jsonb) into v from (
  select id,full_name,phone,role,wilaya,municipality,shop_name,is_verified,is_pro,pro_expires_at,account_status,created_at
  from public.profiles
  where p_search is null or btrim(p_search)='' or full_name ilike '%'||left(btrim(p_search),80)||'%' or shop_name ilike '%'||left(btrim(p_search),80)||'%' or phone ilike '%'||left(btrim(p_search),40)||'%'
  order by created_at desc nulls last limit greatest(1,least(coalesce(p_limit,50),100))
 ) x; return v;
end; $$;
revoke all on function public.ayser_owner_list_users(text,integer) from public,anon;
grant execute on function public.ayser_owner_list_users(text,integer) to authenticated;
create or replace function public.ayser_owner_set_account_status(p_user_id uuid,p_status text,p_reason text default null)
returns boolean language plpgsql security definer set search_path = ''
as $$ declare v_old text; begin
 if not private.is_ayser_owner() then raise exception 'Owner access required'; end if;
 if p_status not in ('active','deactivated') then raise exception 'Invalid account status'; end if;
 select account_status into v_old from public.profiles where id=p_user_id for update;
 if not found then raise exception 'User not found'; end if;
 perform set_config('app.ayser_account_status_rpc','on',true);
 update public.profiles set account_status=p_status,deactivated_at=case when p_status='deactivated' then coalesce(deactivated_at,now()) else null end where id=p_user_id;
 perform private.ayser_owner_audit('account_status_changed',p_user_id,null,jsonb_build_object('from',v_old,'to',p_status,'reason',left(coalesce(p_reason,''),500)));
 return true;
end; $$;
revoke all on function public.ayser_owner_set_account_status(uuid,text,text) from public,anon;
grant execute on function public.ayser_owner_set_account_status(uuid,text,text) to authenticated;
create or replace function public.ayser_owner_review_report(p_report_id uuid,p_status text,p_response text default null)
returns boolean language plpgsql security definer set search_path = ''
as $$ begin
 if not private.is_ayser_owner() then raise exception 'Owner access required'; end if;
 if p_status not in ('under_review','resolved','rejected') then raise exception 'Invalid report status'; end if;
 update public.user_reports set status=p_status,admin_response=nullif(left(btrim(coalesce(p_response,'')),2000),''),updated_at=now(),resolved_at=case when p_status in ('resolved','rejected') then now() else null end where id=p_report_id;
 if not found then raise exception 'Report not found'; end if;
 perform private.ayser_owner_audit('report_reviewed',null,p_report_id::text,jsonb_build_object('status',p_status,'response',left(coalesce(p_response,''),500)));
 return true;
end; $$;
revoke all on function public.ayser_owner_review_report(uuid,text,text) from public,anon;
grant execute on function public.ayser_owner_review_report(uuid,text,text) to authenticated;
create or replace function public.ayser_owner_review_subscription(p_request_id uuid,p_decision text)
returns boolean language plpgsql security definer set search_path = ''
as $$ declare v_request public.subscription_requests%rowtype; begin
 if not private.is_ayser_owner() then raise exception 'Owner access required'; end if;
 if p_decision not in ('approved','rejected') then raise exception 'Invalid subscription decision'; end if;
 select * into v_request from public.subscription_requests where id=p_request_id for update;
 if not found then raise exception 'Subscription request not found'; end if;
 if v_request.status<>'pending' then raise exception 'This request has already been reviewed'; end if;
 if p_decision='approved' then
  update public.profiles set is_pro=true,pro_expires_at=greatest(coalesce(pro_expires_at,now()),now())+make_interval(days=>v_request.duration_days) where id=v_request.merchant_id and role='merchant';
  if not found then raise exception 'Merchant profile not found'; end if;
 end if;
 update public.subscription_requests set status=p_decision where id=p_request_id;
 perform private.ayser_owner_audit('subscription_'||p_decision,v_request.merchant_id,p_request_id::text,jsonb_build_object('amount',v_request.payment_amount,'currency',v_request.payment_currency,'days',v_request.duration_days));
 return true;
end; $$;
revoke all on function public.ayser_owner_review_subscription(uuid,text) from public,anon;
grant execute on function public.ayser_owner_review_subscription(uuid,text) to authenticated;
drop policy if exists "AYSER owner reads PRO receipts" on storage.objects;
create policy "AYSER owner reads PRO receipts" on storage.objects for select to authenticated
using (bucket_id='pro-receipts' and (select private.is_ayser_owner()));
