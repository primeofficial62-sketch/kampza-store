create or replace function public.admin_worker_adjust_wallet(p_user uuid,p_amount numeric,p_note text)
returns numeric language plpgsql security definer
set search_path = pg_catalog, public, auth
as $$
declare bal numeric(14,2); ref text;
begin
 if auth.role() is distinct from 'service_role' then raise exception 'Not authorized'; end if;
 if p_user is null or p_amount is null or p_amount=0 or abs(p_amount)>100000000 then raise exception 'Invalid adjustment'; end if;
 if length(trim(coalesce(p_note,'')))<3 then raise exception 'A reason is required'; end if;
 insert into public.wallets(user_id,balance) values(p_user,0) on conflict(user_id) do nothing;
 select balance into bal from public.wallets where user_id=p_user for update;
 if bal+p_amount<0 then raise exception 'Wallet balance cannot become negative'; end if;
 update public.wallets set balance=balance+p_amount,updated_at=now() where user_id=p_user returning balance into bal;
 ref:='admin-adjust:'||gen_random_uuid()::text;
 insert into public.wallet_tx(user_id,amount,type,note,reference) values(p_user,p_amount,'admin_adjustment',left(trim(p_note),180),ref);
 insert into public.admin_audit_log(actor_role,action,target_table,target_id,details)
 values('owner','wallet_adjusted','wallets',p_user::text,jsonb_build_object('amount',p_amount,'note',left(trim(p_note),180)));
 return bal;
end $$;

create or replace function public.admin_worker_approve_vendor(p_user uuid,p_status text)
returns void language plpgsql security definer
set search_path = pg_catalog, public, auth
as $$
declare v public.vendors%rowtype;
begin
 if auth.role() is distinct from 'service_role' then raise exception 'Not authorized'; end if;
 if p_status not in ('approved','pending','suspended','rejected') then raise exception 'Invalid vendor status'; end if;
 select * into v from public.vendors where user_id=p_user for update;
 if not found then raise exception 'Vendor not found'; end if;
 if p_status='approved' and not coalesce(v.payout_verified,false) then raise exception 'Vendor must verify payout bank account before approval'; end if;
 update public.vendors set status=p_status,updated_at=now() where user_id=p_user;
 insert into public.admin_audit_log(actor_role,action,target_table,target_id,details)
 values('owner','vendor_status_changed','vendors',p_user::text,jsonb_build_object('status',p_status));
end $$;

create or replace function public.admin_worker_mark_payout_paid(p_id uuid,p_ref text)
returns void language plpgsql security definer
set search_path = pg_catalog, public, auth
as $$
begin
 if auth.role() is distinct from 'service_role' then raise exception 'Not authorized'; end if;
 if length(trim(coalesce(p_ref,'')))<3 then raise exception 'A valid transfer reference is required'; end if;
 update public.payouts set status='paid',reference=left(trim(p_ref),160),paid_at=now()
 where id=p_id and status='pending';
 if not found then raise exception 'Pending payout not found or already processed'; end if;
 insert into public.admin_audit_log(actor_role,action,target_table,target_id,details)
 values('owner','payout_paid','payouts',p_id::text,jsonb_build_object('reference',left(trim(p_ref),160)));
end $$;
