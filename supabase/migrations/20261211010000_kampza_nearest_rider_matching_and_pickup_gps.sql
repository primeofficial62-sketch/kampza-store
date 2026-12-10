alter table public.delivery_partners
  add column if not exists current_lat double precision,
  add column if not exists current_lng double precision,
  add column if not exists location_accuracy_m double precision,
  add column if not exists location_updated_at timestamptz;

alter table public.vendors
  add column if not exists pickup_lat double precision,
  add column if not exists pickup_lng double precision,
  add column if not exists pickup_accuracy_m double precision,
  add column if not exists pickup_location_updated_at timestamptz;

create or replace function public.update_delivery_partner_location(p_lat double precision,p_lng double precision,p_accuracy double precision default null)
returns void language plpgsql security definer set search_path=pg_catalog,public,auth as $$
begin
 if auth.uid() is null then raise exception 'Authentication required'; end if;
 if p_lat is null or p_lng is null or p_lat not between -90 and 90 or p_lng not between -180 and 180 then raise exception 'Invalid GPS coordinates'; end if;
 update public.delivery_partners set current_lat=p_lat,current_lng=p_lng,location_accuracy_m=greatest(0,least(coalesce(p_accuracy,0),10000)),location_updated_at=now(),last_seen_at=now(),updated_at=now()
 where user_id=auth.uid() and status='approved' and online=true;
 if not found then raise exception 'Go online with an approved Delivery Partner account first'; end if;
end; $$;

create or replace function public.update_vendor_pickup_location(p_lat double precision,p_lng double precision,p_accuracy double precision default null)
returns void language plpgsql security definer set search_path=pg_catalog,public,auth as $$
begin
 if auth.uid() is null then raise exception 'Authentication required'; end if;
 if p_lat is null or p_lng is null or p_lat not between -90 and 90 or p_lng not between -180 and 180 then raise exception 'Invalid GPS coordinates'; end if;
 update public.vendors set pickup_lat=p_lat,pickup_lng=p_lng,pickup_accuracy_m=greatest(0,least(coalesce(p_accuracy,0),10000)),pickup_location_updated_at=now(),updated_at=now()
 where user_id=auth.uid() and status='approved';
 if not found then raise exception 'Approved vendor account not found'; end if;
 update public.delivery_requests set pickup_lat=p_lat,pickup_lng=p_lng,updated_at=now() where vendor_id=auth.uid() and status='available';
end; $$;

create or replace function public.get_available_delivery_requests()
returns table(id uuid,order_id uuid,vendor_id uuid,buyer_id uuid,pickup_address text,dropoff_address text,state text,city text,pickup_lat double precision,pickup_lng double precision,dropoff_lat double precision,dropoff_lng double precision,distance_km numeric,eta_minutes integer,delivery_fee numeric,rider_earning numeric,tip_amount numeric,status text,created_at timestamptz)
language plpgsql stable security definer set search_path=pg_catalog,public,auth as $$
declare rider_lat double precision; rider_lng double precision;
begin
 if auth.uid() is null then raise exception 'Authentication required'; end if;
 select dp.current_lat,dp.current_lng into rider_lat,rider_lng from public.delivery_partners dp
 where dp.user_id=auth.uid() and dp.status='approved' and dp.online=true and dp.last_seen_at>now()-interval '3 minutes';
 if not found then raise exception 'Go online with an approved Delivery Partner account first'; end if;
 return query
 select r.id,r.order_id,r.vendor_id,r.buyer_id,r.pickup_address,r.dropoff_address,r.state,r.city,r.pickup_lat,r.pickup_lng,r.dropoff_lat,r.dropoff_lng,
 case when rider_lat is not null and rider_lng is not null and r.pickup_lat is not null and r.pickup_lng is not null then
 round((6371*2*asin(sqrt(power(sin(radians(r.pickup_lat-rider_lat)/2),2)+cos(radians(rider_lat))*cos(radians(r.pickup_lat))*power(sin(radians(r.pickup_lng-rider_lng)/2),2))))::numeric,2) else null end,
 r.eta_minutes,r.delivery_fee,r.rider_earning,r.tip_amount,r.status,r.created_at
 from public.delivery_requests r where r.status='available'
 order by case when rider_lat is not null and rider_lng is not null and r.pickup_lat is not null and r.pickup_lng is not null then 0 else 1 end,
 case when rider_lat is not null and rider_lng is not null and r.pickup_lat is not null and r.pickup_lng is not null then
 6371*2*asin(sqrt(power(sin(radians(r.pickup_lat-rider_lat)/2),2)+cos(radians(rider_lat))*cos(radians(r.pickup_lat))*power(sin(radians(r.pickup_lng-rider_lng)/2),2))) else null end asc nulls last,r.created_at desc limit 100;
end; $$;

create or replace function public.kampza_create_delivery_request_on_ready()
returns trigger language plpgsql security definer set search_path=pg_catalog,public as $$
declare o public.orders; v public.vendors; vendor_count integer; fee_share numeric(12,2); tip_share numeric(12,2);
begin
 if new.status='packed' and (tg_op='INSERT' or old.status is distinct from new.status) then
  select * into o from public.orders where id=new.order_id;
  select * into v from public.vendors where user_id=new.vendor_id;
  select greatest(count(distinct vendor_id),1) into vendor_count from public.order_items where order_id=new.order_id;
  fee_share=round(coalesce(o.delivery_fee,0)/vendor_count,2);tip_share=round(coalesce(o.delivery_tip,0)/vendor_count,2);
  insert into public.delivery_requests(order_id,vendor_id,buyer_id,pickup_address,dropoff_address,state,city,pickup_lat,pickup_lng,dropoff_lat,dropoff_lng,delivery_fee,rider_earning,tip_amount,status)
  values(o.id,new.vendor_id,o.buyer_id,coalesce(v.location,'Vendor pickup'),coalesce(o.delivery_address,o.address,'Customer destination'),null,null,v.pickup_lat,v.pickup_lng,o.location_lat,o.location_lng,fee_share,fee_share,tip_share,'available')
  on conflict(order_id,vendor_id) do update set updated_at=now(),pickup_lat=coalesce(excluded.pickup_lat,public.delivery_requests.pickup_lat),pickup_lng=coalesce(excluded.pickup_lng,public.delivery_requests.pickup_lng),dropoff_lat=coalesce(excluded.dropoff_lat,public.delivery_requests.dropoff_lat),dropoff_lng=coalesce(excluded.dropoff_lng,public.delivery_requests.dropoff_lng)
  where public.delivery_requests.status='available';
 end if; return new;
end; $$;

create or replace function public.accept_delivery_request(p_request_id uuid)
returns public.delivery_assignments language plpgsql security definer set search_path=pg_catalog,public,auth as $$
declare p public.delivery_partners;r public.delivery_requests;a public.delivery_assignments;
begin
 select * into p from public.delivery_partners where user_id=auth.uid() and status='approved' and online=true and last_seen_at>now()-interval '3 minutes' for update;
 if not found then raise exception 'Go online with an approved Delivery Partner account first'; end if;
 select * into r from public.delivery_requests where id=p_request_id and status='available' for update;
 if not found then raise exception 'This delivery is no longer available'; end if;
 insert into public.delivery_assignments(request_id,rider_id,status) values(r.id,auth.uid(),'accepted') returning * into a;
 update public.delivery_requests set status='assigned',updated_at=now() where id=r.id;
 insert into public.delivery_events(assignment_id,actor_id,event,note) values(a.id,auth.uid(),'accepted','Delivery accepted by rider');return a;
end; $$;

revoke all on function public.update_delivery_partner_location(double precision,double precision,double precision) from public,anon;
grant execute on function public.update_delivery_partner_location(double precision,double precision,double precision) to authenticated;
revoke all on function public.update_vendor_pickup_location(double precision,double precision,double precision) from public,anon;
grant execute on function public.update_vendor_pickup_location(double precision,double precision,double precision) to authenticated;
revoke all on function public.get_available_delivery_requests() from public,anon;
grant execute on function public.get_available_delivery_requests() to authenticated;
revoke all on function public.accept_delivery_request(uuid) from public,anon;
grant execute on function public.accept_delivery_request(uuid) to authenticated;
