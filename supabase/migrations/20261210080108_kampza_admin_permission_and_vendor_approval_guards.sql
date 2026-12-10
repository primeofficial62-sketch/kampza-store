
create or replace function public.admin_users()
returns jsonb language plpgsql stable security definer
set search_path = pg_catalog, public, auth, kampza_private
as $$
declare r text; out_json jsonb;
begin
 r:=kampza_private.current_admin_role();
 if r is null or r not in ('owner','manager','finance','operations','support') then raise exception 'Admin access required'; end if;
 select coalesce(jsonb_agg(jsonb_build_object(
   'id',u.id,'email',u.email,
   'name',coalesce(nullif(u.raw_user_meta_data->>'full_name',''),nullif(u.raw_user_meta_data->>'name',''),nullif(trim(coalesce(u.raw_user_meta_data->>'first_name','')||' '||coalesce(u.raw_user_meta_data->>'last_name','')),'') ),
   'joined',u.created_at,'balance',coalesce(w.balance,0)
 ) order by u.created_at desc),'[]'::jsonb)
 into out_json from auth.users u left join public.wallets w on w.user_id=u.id;
 return out_json;
end $$;

create or replace function public.admin_set_role(p_email text,p_role text,p_active boolean default true)
returns void language plpgsql security definer
set search_path = pg_catalog, public, auth, kampza_private
as $$
declare r text; old_role text; active_owners integer;
begin
 r:=kampza_private.current_admin_role();
 if r is distinct from 'owner' then raise exception 'Owner role required'; end if;
 if p_email is null or length(trim(p_email))<5 or position('@' in p_email)=0 then raise exception 'A valid email is required'; end if;
 if p_role not in ('owner','manager','finance','operations','support','marketing') then raise exception 'Invalid admin role'; end if;
 select role into old_role from kampza_private.admin_members where lower(email)=lower(trim(p_email));
 if old_role='owner' and (p_role<>'owner' or not coalesce(p_active,true)) then
  select count(*) into active_owners from kampza_private.admin_members where role='owner' and active=true and lower(email)<>lower(trim(p_email));
  if active_owners=0 then raise exception 'The last active owner cannot be removed or demoted'; end if;
 end if;
 insert into kampza_private.admin_members(email,role,active)
 values(lower(trim(p_email)),p_role,coalesce(p_active,true))
 on conflict(email) do update set role=excluded.role,active=excluded.active,updated_at=now();
 insert into public.admin_audit_log(actor_role,actor_id,action,target_table,target_id,details)
 values(r,auth.uid(),'admin_role_set','admin_members',lower(trim(p_email)),jsonb_build_object('role',p_role,'active',p_active));
end $$;

create or replace function public.apply_vendor(
 p_business_name text,p_category text,p_location text,p_description text,p_phone text,
 p_bank_name text,p_account_number text,p_account_name text
) returns void language plpgsql security definer
set search_path=pg_catalog,public,auth
as $$
begin
 if auth.uid() is null then raise exception 'Authentication required'; end if;
 insert into vendors(user_id,status,business_name,category,location,description,phone,bank_name,account_number,account_name,bank_code,payout_verified,payout_verified_at)
 values(auth.uid(),'pending',left(trim(p_business_name),60),left(trim(p_category),80),left(trim(p_location),120),
 left(coalesce(p_description,''),500),left(coalesce(p_phone,''),30),left(trim(p_bank_name),120),
 left(trim(p_account_number),10),left(coalesce(trim(p_account_name),''),120),null,false,null)
 on conflict(user_id) do update set
 status=case when vendors.status='approved' then vendors.status else 'pending' end,
 business_name=excluded.business_name,category=excluded.category,location=excluded.location,
 description=excluded.description,phone=excluded.phone,bank_name=excluded.bank_name,
 account_number=excluded.account_number,account_name=excluded.account_name,
 bank_code=null,payout_verified=false,payout_verified_at=null,updated_at=now();
end $$;

create or replace function public.approve_vendor(p_user uuid,p_status text)
returns void language plpgsql security definer
set search_path = pg_catalog, public, auth, kampza_private
as $$
declare r text; v public.vendors%rowtype;
begin
 r:=kampza_private.current_admin_role();
 if r is null or r not in ('owner','manager') then raise exception 'Owner or manager role required'; end if;
 if p_status not in ('approved','pending','suspended','rejected') then raise exception 'Invalid vendor status'; end if;
 select * into v from public.vendors where user_id=p_user for update;
 if not found then raise exception 'Vendor not found'; end if;
 if p_status='approved' and not coalesce(v.payout_verified,false) then
  raise exception 'Vendor must verify their payout bank account before approval';
 end if;
 update public.vendors set status=p_status,updated_at=now() where user_id=p_user;
 insert into public.admin_audit_log(actor_role,actor_id,action,target_table,target_id,details)
 values(r,auth.uid(),'vendor_status_changed','vendors',p_user::text,jsonb_build_object('status',p_status));
end $$;

create or replace function public.admin_adjust_wallet(p_user uuid,p_amount numeric,p_note text)
returns numeric language plpgsql security definer
set search_path = pg_catalog, public, auth, kampza_private
as $$
declare r text; new_balance numeric(14,2); ref text;
begin
 r:=kampza_private.current_admin_role();
 if r is null or r not in ('owner','finance') then raise exception 'Owner or finance role required'; end if;
 if p_user is null or p_amount is null or p_amount=0 or abs(p_amount)>100000000 then raise exception 'Invalid adjustment amount'; end if;
 if length(trim(coalesce(p_note,'')))<3 then raise exception 'A reason is required'; end if;
 insert into public.wallets(user_id,balance) values(p_user,0) on conflict(user_id) do nothing;
 select balance into new_balance from public.wallets where user_id=p_user for update;
 if new_balance+p_amount<0 then raise exception 'Wallet balance cannot become negative'; end if;
 update public.wallets set balance=balance+p_amount,updated_at=now() where user_id=p_user returning balance into new_balance;
 ref:='admin-adjust:'||gen_random_uuid()::text;
 insert into public.wallet_tx(user_id,amount,type,title,note,reference)
 values(p_user,p_amount,'admin_adjustment','Admin wallet adjustment',left(trim(p_note),180),ref);
 insert into public.admin_audit_log(actor_role,actor_id,action,target_table,target_id,details)
 values(r,auth.uid(),'wallet_adjusted','wallets',p_user::text,jsonb_build_object('amount',p_amount,'note',left(trim(p_note),180)));
 return new_balance;
end $$;

create or replace function public.mark_payout_paid(p_id uuid,p_ref text)
returns void language plpgsql security definer
set search_path = pg_catalog, public, auth, kampza_private
as $$
declare r text;
begin
 r:=kampza_private.current_admin_role();
 if r is null or r not in ('owner','finance') then raise exception 'Owner or finance role required'; end if;
 if length(trim(coalesce(p_ref,'')))<3 then raise exception 'A valid transfer reference is required'; end if;
 update public.payouts set status='paid',reference=left(trim(p_ref),160),paid_at=now()
 where id=p_id and status='pending';
 if not found then raise exception 'Pending payout not found or already processed'; end if;
 insert into public.admin_audit_log(actor_role,actor_id,action,target_table,target_id,details)
 values(r,auth.uid(),'payout_paid','payouts',p_id::text,jsonb_build_object('reference',left(trim(p_ref),160)));
end $$;
