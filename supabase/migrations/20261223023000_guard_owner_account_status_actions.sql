create or replace function private.ayser_owner_set_account_status(p_user_id uuid,p_status text,p_reason text default null)
returns boolean language plpgsql security definer set search_path=''
as $$ declare v_old text; begin
 if not private.is_ayser_owner() then raise exception 'Owner access required'; end if;
 if p_status not in ('active','deactivated') then raise exception 'Invalid account status'; end if;
 select account_status into v_old from public.profiles where id=p_user_id for update;
 if not found then raise exception 'User not found'; end if;
 if v_old='pending_deletion' then raise exception 'Pending deletion accounts must be handled through the account deletion workflow'; end if;
 perform set_config('app.ayser_account_status_rpc','on',true);
 update public.profiles set account_status=p_status,deactivated_at=case when p_status='deactivated' then coalesce(deactivated_at,now()) else null end where id=p_user_id;
 perform private.ayser_owner_audit('account_status_changed',p_user_id,null,jsonb_build_object('from',v_old,'to',p_status,'reason',left(coalesce(p_reason,''),500)));
 return true;
end; $$;
revoke all on function private.ayser_owner_set_account_status(uuid,text,text) from public,anon;
grant execute on function private.ayser_owner_set_account_status(uuid,text,text) to authenticated;