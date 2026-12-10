create or replace function public.kampza_create_delivery_request_on_ready()
returns trigger language plpgsql security definer set search_path=pg_catalog,public as $$
declare o public.orders; v public.vendors;
begin
 if new.status='packed' and (tg_op='INSERT' or old.status is distinct from new.status) then
  select * into o from public.orders where id=new.order_id;
  select * into v from public.vendors where user_id=new.vendor_id;
  insert into public.delivery_requests(order_id,vendor_id,buyer_id,pickup_address,dropoff_address,state,city,dropoff_lat,dropoff_lng,delivery_fee,rider_earning,tip_amount,status)
  values(o.id,new.vendor_id,o.buyer_id,coalesce(v.location,'Vendor pickup'),coalesce(o.delivery_address,o.address,'Customer destination'),
   null,null,o.location_lat,o.location_lng,coalesce(o.delivery_fee,0),coalesce(o.delivery_fee,0),coalesce(o.delivery_tip,0),'available')
  on conflict(order_id,vendor_id) do update set updated_at=now(),dropoff_lat=excluded.dropoff_lat,dropoff_lng=excluded.dropoff_lng
  where public.delivery_requests.status='available';
 end if;
 return new;
end $$;