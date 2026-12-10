alter table public.orders add column if not exists delivery_tip numeric(12,2) not null default 0 check(delivery_tip>=0);
create or replace function public.set_order_delivery_tip(p_code text,p_tip numeric)
returns public.orders language plpgsql security definer set search_path=pg_catalog,public,auth as $$
declare o public.orders;
begin
 if auth.uid() is null then raise exception 'Authentication required'; end if;
 if p_tip is null or p_tip<0 or p_tip>50000 then raise exception 'Enter a valid tip amount'; end if;
 select * into o from public.orders where code=p_code and buyer_id=auth.uid() for update;
 if not found then raise exception 'Order not found'; end if;
 if o.paid or o.status not in ('pending','processing') then raise exception 'The tip can no longer be changed for this order'; end if;
 update public.orders set delivery_tip=p_tip,total=total+p_tip,updated_at=now() where id=o.id returning * into o;
 return o;
end $$;
revoke all on function public.set_order_delivery_tip(text,numeric) from public;
grant execute on function public.set_order_delivery_tip(text,numeric) to authenticated;
create or replace function public.kampza_create_delivery_request_on_ready()
returns trigger language plpgsql security definer set search_path=pg_catalog,public as $$
declare o public.orders; v public.vendors;
begin
 if new.status='ready' and (tg_op='INSERT' or old.status is distinct from new.status) then
  select * into o from public.orders where id=new.order_id;
  select * into v from public.vendors where user_id=new.vendor_id;
  insert into public.delivery_requests(order_id,vendor_id,buyer_id,pickup_address,dropoff_address,state,city,delivery_fee,rider_earning,tip_amount,status)
  values(o.id,new.vendor_id,o.buyer_id,coalesce(v.location,'Vendor pickup'),coalesce(o.delivery_address,o.address,'Customer destination'),
   null,null,coalesce(o.delivery_fee,0),coalesce(o.delivery_fee,0),coalesce(o.delivery_tip,0),'available')
  on conflict(order_id,vendor_id) do update set updated_at=now()
  where public.delivery_requests.status='available';
 end if;
 return new;
end $$;