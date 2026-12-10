create or replace function public.admin_worker_overview()
returns jsonb language plpgsql stable security definer
set search_path = pg_catalog, public, auth, kampza_private
as $$
begin
 if auth.role() <> 'service_role' then raise exception 'Not authorized'; end if;
 return jsonb_build_object(
  'customers',(select count(*) from auth.users),
  'orders',(select count(*) from public.orders),
  'open_orders',(select count(*) from public.orders where status not in ('completed','cancelled')),
  'paid_sales',(select coalesce(sum(total),0) from public.orders where paid=true),
  'products',(select count(*) from public.products),
  'active_products',(select count(*) from public.products where active=true),
  'pending_vendors',(select count(*) from public.vendors where status='pending'),
  'approved_vendors',(select count(*) from public.vendors where status='approved'),
  'pending_payouts',(select count(*) from public.payouts where status='pending'),
  'pending_payout_amount',(select coalesce(sum(amount),0) from public.payouts where status='pending'),
  'quotes',(select count(*) from public.quotes where status in ('pending','open')),
  'support_unread',(select coalesce(sum(buyer_unread+vendor_unread),0) from public.conversations),
  'push_subscriptions',(select count(*) from public.push_subscriptions),
  'daily_active',(select count(distinct user_id) from kampza_private.daily_open_log where open_date=current_date)
 );
end $$;
revoke all on function public.admin_worker_overview() from public,anon,authenticated;
grant execute on function public.admin_worker_overview() to service_role;

create or replace function public.admin_worker_deletion_requests()
returns jsonb language plpgsql stable security definer
set search_path = pg_catalog, kampza_private, auth
as $$
begin
 if auth.role() <> 'service_role' then raise exception 'Not authorized'; end if;
 return coalesce((select jsonb_agg(jsonb_build_object(
  'id',id,'user_id',user_id,'email',email,'status',status,'created_at',created_at
 ) order by created_at desc) from kampza_private.account_deletion_requests where status in ('pending','processing')),'[]'::jsonb);
end $$;
revoke all on function public.admin_worker_deletion_requests() from public,anon,authenticated;
grant execute on function public.admin_worker_deletion_requests() to service_role;

create or replace function public.admin_worker_set_deletion_status(p_id uuid,p_status text)
returns void language plpgsql security definer
set search_path = pg_catalog, public, auth, kampza_private
as $$
begin
 if auth.role() <> 'service_role' then raise exception 'Not authorized'; end if;
 if p_status not in ('processing','rejected') then raise exception 'Invalid deletion request status'; end if;
 update kampza_private.account_deletion_requests set status=p_status
 where id=p_id and status in ('pending','processing');
 if not found then raise exception 'Deletion request not found'; end if;
 insert into public.admin_audit_log(actor_role,action,target_table,target_id,details)
 values('owner','account_deletion_request_updated','account_deletion_requests',p_id::text,jsonb_build_object('status',p_status));
end $$;
revoke all on function public.admin_worker_set_deletion_status(uuid,text) from public,anon,authenticated;
grant execute on function public.admin_worker_set_deletion_status(uuid,text) to service_role;

create or replace function public.admin_worker_set_role(p_email text,p_role text,p_active boolean default true)
returns void language plpgsql security definer
set search_path = pg_catalog, public, auth, kampza_private
as $$
declare old_role text; active_owners integer;
begin
 if auth.role() <> 'service_role' then raise exception 'Not authorized'; end if;
 if p_email is null or length(trim(p_email))<5 or position('@' in p_email)=0 then raise exception 'A valid email is required'; end if;
 if p_role not in ('owner','manager','finance','operations','support','marketing') then raise exception 'Invalid role'; end if;
 select role into old_role from kampza_private.admin_members where lower(email)=lower(trim(p_email));
 if old_role='owner' and (p_role<>'owner' or not coalesce(p_active,true)) then
  select count(*) into active_owners from kampza_private.admin_members
  where role='owner' and active=true and lower(email)<>lower(trim(p_email));
  if active_owners=0 then raise exception 'The last active owner cannot be removed or demoted'; end if;
 end if;
 insert into kampza_private.admin_members(email,role,active)
 values(lower(trim(p_email)),p_role,coalesce(p_active,true))
 on conflict(email) do update set role=excluded.role,active=excluded.active,updated_at=now();
 insert into public.admin_audit_log(actor_role,action,target_table,target_id,details)
 values('owner','admin_role_set','admin_members',lower(trim(p_email)),jsonb_build_object('role',p_role,'active',p_active));
end $$;
revoke all on function public.admin_worker_set_role(text,text,boolean) from public,anon,authenticated;
grant execute on function public.admin_worker_set_role(text,text,boolean) to service_role;
