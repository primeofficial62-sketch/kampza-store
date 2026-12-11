-- Respect rider-configured working days, hours and preferred delivery zones.
create or replace function public.get_available_delivery_requests()
returns table(
 id uuid,order_id uuid,vendor_id uuid,buyer_id uuid,pickup_address text,dropoff_address text,
 state text,city text,pickup_lat double precision,pickup_lng double precision,
 dropoff_lat double precision,dropoff_lng double precision,distance_km numeric,eta_minutes integer,
 delivery_fee numeric,rider_earning numeric,tip_amount numeric,status text,created_at timestamptz
) language plpgsql stable security definer
set search_path=pg_catalog,public,auth
as $$
declare rider_lat double precision;rider_lng double precision; rider public.delivery_partners%rowtype;
 local_day text;local_time time;
begin
 if auth.uid() is null then raise exception 'Authentication required'; end if;
 select * into rider from public.delivery_partners dp
 where dp.user_id=auth.uid() and dp.status='approved' and dp.online=true
 and dp.wallet_setup_status='active' and dp.last_seen_at>now()-interval '3 minutes';
 if not found then raise exception 'Go online with an approved Delivery Partner account and active wallet first'; end if;
 rider_lat:=rider.current_lat;rider_lng:=rider.current_lng;
 local_day:=to_char(now() at time zone 'Africa/Lagos','FMDay');
 local_time:=(now() at time zone 'Africa/Lagos')::time;
 return query
 select r.id,r.order_id,r.vendor_id,r.buyer_id,r.pickup_address,r.dropoff_address,r.state,r.city,
 r.pickup_lat,r.pickup_lng,r.dropoff_lat,r.dropoff_lng,
 case when rider_lat is not null and rider_lng is not null and r.pickup_lat is not null and r.pickup_lng is not null
 then round((6371*2*asin(sqrt(power(sin(radians(r.pickup_lat-rider_lat)/2),2)+cos(radians(rider_lat))*cos(radians(r.pickup_lat))*power(sin(radians(r.pickup_lng-rider_lng)/2),2))))::numeric,2) else null end,
 r.eta_minutes,r.delivery_fee,r.rider_earning,r.tip_amount,r.status,r.created_at
 from public.delivery_requests r
 where r.status='available'
 and (coalesce(array_length(rider.delivery_zones,1),0)=0 or exists(
   select 1 from unnest(rider.delivery_zones) z where lower(trim(z)) in (lower(trim(coalesce(r.city,''))),lower(trim(coalesce(r.state,''))))
 ))
 and (coalesce(array_length(rider.available_days,1),0)=0 or local_day=any(rider.available_days))
 and (rider.preferred_start_time is null or rider.preferred_end_time is null
   or case when rider.preferred_start_time<=rider.preferred_end_time
      then local_time between rider.preferred_start_time and rider.preferred_end_time
      else local_time>=rider.preferred_start_time or local_time<=rider.preferred_end_time end)
 order by
 case when rider_lat is not null and rider_lng is not null and r.pickup_lat is not null and r.pickup_lng is not null then 0 else 1 end,
 case when rider_lat is not null and rider_lng is not null and r.pickup_lat is not null and r.pickup_lng is not null
 then 6371*2*asin(sqrt(power(sin(radians(r.pickup_lat-rider_lat)/2),2)+cos(radians(rider_lat))*cos(radians(r.pickup_lat))*power(sin(radians(r.pickup_lng-rider_lng)/2),2))) else null end asc nulls last,
 r.created_at desc limit 100;
end $$;