
alter table public.delivery_partners add column if not exists withdrawn_at timestamptz;
alter table public.delivery_partners drop constraint if exists delivery_partners_status_check;
alter table public.delivery_partners add constraint delivery_partners_status_check
 check (status in ('pending','approved','rejected','suspended','withdrawn'));

create or replace function public.withdraw_delivery_partner_account()
returns text language plpgsql security definer
set search_path = pg_catalog, public, auth
as $$
declare v_user uuid := auth.uid();
begin
 if v_user is null then raise exception 'Please sign in again.'; end if;
 perform 1 from public.delivery_partners where user_id=v_user for update;
 if not found then raise exception 'No delivery partner account was found.'; end if;
 if exists (select 1 from public.delivery_assignments where rider_id=v_user and status not in ('delivered','cancelled','failed')) then
   raise exception 'You still have an active delivery. Complete it or contact KAMPZA Support before closing your delivery account.';
 end if;
 update public.delivery_partners set status='withdrawn',online=false,withdrawn_at=now(),wallet_setup_status='setup_required',
 wallet_pin_set_at=null,wallet_activated_at=null,updated_at=now() where user_id=v_user;
 delete from public.delivery_partner_wallet_security where user_id=v_user;
 return 'withdrawn';
end;
$$;
revoke all on function public.withdraw_delivery_partner_account() from public;
grant execute on function public.withdraw_delivery_partner_account() to authenticated;

create or replace function public.apply_delivery_partner(
 p_full_name text,p_phone text,p_address text,p_state text,p_city text,p_operating_area text,p_vehicle_type text,
 p_vehicle_make text default null,p_vehicle_model text default null,p_vehicle_colour text default null,
 p_vehicle_registration text default null,p_emergency_name text default null,p_emergency_phone text default null
) returns public.delivery_partners
language plpgsql security definer set search_path=pg_catalog,public,auth
as $$
declare v public.delivery_partners; v_old_status text;
begin
 if auth.uid() is null then raise exception 'Authentication required'; end if;
 if length(trim(coalesce(p_full_name,'')))<2 or length(trim(coalesce(p_phone,'')))<7 or length(trim(coalesce(p_address,'')))<5
   or length(trim(coalesce(p_state,'')))<2 or length(trim(coalesce(p_city,'')))<2 then raise exception 'Complete all required personal and location details'; end if;
 if p_vehicle_type not in ('motorcycle','bicycle','car','walking','van') then raise exception 'Choose a valid vehicle type'; end if;
 select status into v_old_status from public.delivery_partners where user_id=auth.uid() for update;
 if v_old_status is not null and v_old_status not in ('rejected','withdrawn') then
   raise exception 'Your existing delivery partner application is still active. Contact KAMPZA Support if you need help.';
 end if;
 if v_old_status in ('rejected','withdrawn') then delete from public.delivery_partner_wallet_security where user_id=auth.uid(); end if;
 insert into public.delivery_partners(user_id,full_name,phone,address,state,city,operating_area,vehicle_type,vehicle_make,vehicle_model,vehicle_colour,vehicle_registration,emergency_name,emergency_phone,status,online,wallet_setup_status,wallet_pin_set_at,wallet_activated_at,withdrawn_at)
 values(auth.uid(),left(trim(p_full_name),100),left(trim(p_phone),30),left(trim(p_address),250),left(trim(p_state),80),left(trim(p_city),100),left(coalesce(p_operating_area,''),150),p_vehicle_type,left(coalesce(p_vehicle_make,''),80),left(coalesce(p_vehicle_model,''),80),left(coalesce(p_vehicle_colour,''),50),left(coalesce(p_vehicle_registration,''),40),left(coalesce(p_emergency_name,''),100),left(coalesce(p_emergency_phone,''),30),'pending',false,'setup_required',null,null,null)
 on conflict(user_id) do update set full_name=excluded.full_name,phone=excluded.phone,address=excluded.address,state=excluded.state,city=excluded.city,operating_area=excluded.operating_area,
 vehicle_type=excluded.vehicle_type,vehicle_make=excluded.vehicle_make,vehicle_model=excluded.vehicle_model,vehicle_colour=excluded.vehicle_colour,vehicle_registration=excluded.vehicle_registration,
 emergency_name=excluded.emergency_name,emergency_phone=excluded.emergency_phone,status='pending',online=false,rejection_reason=null,wallet_setup_status='setup_required',
 wallet_pin_set_at=null,wallet_activated_at=null,withdrawn_at=null,updated_at=now()
 returning * into v;
 return v;
end;
$$;
revoke all on function public.apply_delivery_partner(text,text,text,text,text,text,text,text,text,text,text,text,text) from public;
grant execute on function public.apply_delivery_partner(text,text,text,text,text,text,text,text,text,text,text,text,text) to authenticated;
