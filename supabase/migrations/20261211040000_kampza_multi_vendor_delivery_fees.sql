create or replace function public.kampza_create_delivery_request_on_ready()
returns trigger language plpgsql security definer set search_path=pg_catalog,public as $$
declare o public.orders; v public.vendors; vendor_count integer; fee_share numeric(12,2); tip_share numeric(12,2);
begin
 if new.status='packed' and (tg_op='INSERT' or old.status is distinct from new.status) then
  select * into o from public.orders where id=new.order_id;
  select * into v from public.vendors where user_id=new.vendor_id;
  select greatest(count(distinct vendor_id),1) into vendor_count from public.order_items where order_id=new.order_id;
  fee_share=round(coalesce(o.delivery_fee,0)/vendor_count,2);
  tip_share=round(coalesce(o.delivery_tip,0)/vendor_count,2);
  insert into public.delivery_requests(order_id,vendor_id,buyer_id,pickup_address,dropoff_address,state,city,dropoff_lat,dropoff_lng,delivery_fee,rider_earning,tip_amount,status)
  values(o.id,new.vendor_id,o.buyer_id,coalesce(v.location,'Vendor pickup'),coalesce(o.delivery_address,o.address,'Customer destination'),
   null,null,o.location_lat,o.location_lng,fee_share,fee_share,tip_share,'available')
  on conflict(order_id,vendor_id) do update set updated_at=now(),dropoff_lat=excluded.dropoff_lat,dropoff_lng=excluded.dropoff_lng
  where public.delivery_requests.status='available';
 end if;
 return new;
end $$;