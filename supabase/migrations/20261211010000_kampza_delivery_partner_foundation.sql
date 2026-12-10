-- KAMPZA Delivery Partner foundation. No government ID or driver's licence fields are collected.
create extension if not exists pgcrypto;

create table if not exists public.delivery_partners (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null unique references auth.users(id) on delete cascade,
  status text not null default 'pending' check (status in ('pending','approved','rejected','suspended')),
  full_name text not null,
  phone text not null,
  address text not null,
  state text not null,
  city text not null,
  operating_area text,
  vehicle_type text not null check (vehicle_type in ('motorcycle','bicycle','car','walking','van')),
  vehicle_make text,
  vehicle_model text,
  vehicle_colour text,
  vehicle_registration text,
  emergency_name text,
  emergency_phone text,
  bank_name text,
  bank_account_name text,
  bank_account_number text,
  online boolean not null default false,
  last_seen_at timestamptz,
  rating numeric(3,2) not null default 0,
  completed_trips integer not null default 0,
  rejection_reason text,
  approved_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index if not exists delivery_partners_status_city_idx on public.delivery_partners(status,state,city,online);

create table if not exists public.delivery_requests (
  id uuid primary key default gen_random_uuid(),
  order_id uuid not null references public.orders(id) on delete cascade,
  vendor_id uuid not null references public.vendors(user_id) on delete cascade,
  buyer_id uuid not null references auth.users(id) on delete cascade,
  pickup_address text,
  dropoff_address text,
  state text,
  city text,
  pickup_lat double precision,
  pickup_lng double precision,
  dropoff_lat double precision,
  dropoff_lng double precision,
  distance_km numeric(8,2),
  eta_minutes integer,
  delivery_fee numeric(12,2) not null default 0,
  rider_earning numeric(12,2) not null default 0,
  tip_amount numeric(12,2) not null default 0,
  status text not null default 'available' check(status in ('available','assigned','picked_up','on_the_way','arrived','delivered','cancelled','failed')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique(order_id,vendor_id)
);
create index if not exists delivery_requests_open_idx on public.delivery_requests(status,city,created_at desc);

create table if not exists public.delivery_assignments (
  id uuid primary key default gen_random_uuid(),
  request_id uuid not null unique references public.delivery_requests(id) on delete cascade,
  rider_id uuid not null references auth.users(id) on delete cascade,
  status text not null default 'accepted' check(status in ('accepted','at_pickup','picked_up','on_the_way','arrived','delivered','cancelled','failed')),
  accepted_at timestamptz not null default now(),
  picked_up_at timestamptz,
  delivered_at timestamptz,
  updated_at timestamptz not null default now()
);
create index if not exists delivery_assignments_rider_idx on public.delivery_assignments(rider_id,status,accepted_at desc);

create table if not exists public.delivery_locations (
  assignment_id uuid primary key references public.delivery_assignments(id) on delete cascade,
  rider_id uuid not null references auth.users(id) on delete cascade,
  lat double precision not null check(lat between -90 and 90),
  lng double precision not null check(lng between -180 and 180),
  accuracy_m double precision,
  heading double precision,
  speed_mps double precision,
  recorded_at timestamptz not null default now()
);
create index if not exists delivery_locations_rider_idx on public.delivery_locations(rider_id,recorded_at desc);

create table if not exists public.delivery_events (
  id uuid primary key default gen_random_uuid(),
  assignment_id uuid not null references public.delivery_assignments(id) on delete cascade,
  actor_id uuid references auth.users(id) on delete set null,
  event text not null,
  note text,
  created_at timestamptz not null default now()
);
create index if not exists delivery_events_assignment_idx on public.delivery_events(assignment_id,created_at);

create table if not exists public.delivery_ratings (
  id uuid primary key default gen_random_uuid(),
  assignment_id uuid not null unique references public.delivery_assignments(id) on delete cascade,
  rider_id uuid not null references auth.users(id) on delete cascade,
  buyer_id uuid not null references auth.users(id) on delete cascade,
  rating integer not null check(rating between 1 and 5),
  comment text,
  created_at timestamptz not null default now()
);

alter table public.delivery_partners enable row level security;
alter table public.delivery_requests enable row level security;
alter table public.delivery_assignments enable row level security;
alter table public.delivery_locations enable row level security;
alter table public.delivery_events enable row level security;
alter table public.delivery_ratings enable row level security;

drop policy if exists delivery_partner_read_self on public.delivery_partners;
create policy delivery_partner_read_self on public.delivery_partners for select to authenticated using(user_id=auth.uid());
drop policy if exists delivery_partner_apply_self on public.delivery_partners;
create policy delivery_partner_apply_self on public.delivery_partners for insert to authenticated with check(user_id=auth.uid() and status='pending' and online=false);
drop policy if exists delivery_partner_update_self on public.delivery_partners;
create policy delivery_partner_update_self on public.delivery_partners for update to authenticated using(user_id=auth.uid() and status in ('pending','approved')) with check(user_id=auth.uid() and status in ('pending','approved'));
drop policy if exists delivery_request_read_eligible on public.delivery_requests;
create policy delivery_request_read_eligible on public.delivery_requests for select to authenticated using (
  buyer_id=auth.uid()
  or vendor_id=auth.uid()
  or exists(select 1 from public.delivery_assignments a where a.request_id=id and a.rider_id=auth.uid())
  or exists(select 1 from public.delivery_partners p where p.user_id=auth.uid() and p.status='approved' and p.online=true and p.city=delivery_requests.city and p.state=delivery_requests.state)
);
drop policy if exists delivery_assignment_read_participants on public.delivery_assignments;
create policy delivery_assignment_read_participants on public.delivery_assignments for select to authenticated using (
 rider_id=auth.uid() or exists(select 1 from public.delivery_requests r where r.id=request_id and (r.buyer_id=auth.uid() or r.vendor_id=auth.uid()))
);
drop policy if exists delivery_location_read_participants on public.delivery_locations;
create policy delivery_location_read_participants on public.delivery_locations for select to authenticated using (
 rider_id=auth.uid() or exists(select 1 from public.delivery_assignments a join public.delivery_requests r on r.id=a.request_id where a.id=assignment_id and (r.buyer_id=auth.uid() or r.vendor_id=auth.uid()))
);
drop policy if exists delivery_location_write_rider on public.delivery_locations;
create policy delivery_location_write_rider on public.delivery_locations for insert to authenticated with check(rider_id=auth.uid() and exists(select 1 from public.delivery_assignments a where a.id=assignment_id and a.rider_id=auth.uid() and a.status in ('accepted','at_pickup','picked_up','on_the_way','arrived')));
drop policy if exists delivery_location_update_rider on public.delivery_locations;
create policy delivery_location_update_rider on public.delivery_locations for update to authenticated using(rider_id=auth.uid()) with check(rider_id=auth.uid());
drop policy if exists delivery_events_read_participants on public.delivery_events;
create policy delivery_events_read_participants on public.delivery_events for select to authenticated using (
 actor_id=auth.uid() or exists(select 1 from public.delivery_assignments a join public.delivery_requests r on r.id=a.request_id where a.id=assignment_id and (r.buyer_id=auth.uid() or r.vendor_id=auth.uid()))
);
drop policy if exists delivery_ratings_read_participants on public.delivery_ratings;
create policy delivery_ratings_read_participants on public.delivery_ratings for select to authenticated using(rider_id=auth.uid() or buyer_id=auth.uid());

create or replace function public.apply_delivery_partner(
 p_full_name text,p_phone text,p_address text,p_state text,p_city text,p_operating_area text,
 p_vehicle_type text,p_vehicle_make text default null,p_vehicle_model text default null,
 p_vehicle_colour text default null,p_vehicle_registration text default null,
 p_emergency_name text default null,p_emergency_phone text default null
) returns public.delivery_partners
language plpgsql security definer set search_path=pg_catalog,public,auth as $$
declare v public.delivery_partners;
begin
 if auth.uid() is null then raise exception 'Authentication required'; end if;
 if length(trim(coalesce(p_full_name,'')))<2 or length(trim(coalesce(p_phone,'')))<7 or length(trim(coalesce(p_address,'')))<5
   or length(trim(coalesce(p_state,'')))<2 or length(trim(coalesce(p_city,'')))<2 then raise exception 'Complete all required personal and location details'; end if;
 if p_vehicle_type not in ('motorcycle','bicycle','car','walking','van') then raise exception 'Choose a valid vehicle type'; end if;
 insert into public.delivery_partners(user_id,full_name,phone,address,state,city,operating_area,vehicle_type,vehicle_make,vehicle_model,vehicle_colour,vehicle_registration,emergency_name,emergency_phone,status,online)
 values(auth.uid(),left(trim(p_full_name),100),left(trim(p_phone),30),left(trim(p_address),250),left(trim(p_state),80),left(trim(p_city),100),left(coalesce(p_operating_area,''),150),p_vehicle_type,left(coalesce(p_vehicle_make,''),80),left(coalesce(p_vehicle_model,''),80),left(coalesce(p_vehicle_colour,''),50),left(coalesce(p_vehicle_registration,''),40),left(coalesce(p_emergency_name,''),100),left(coalesce(p_emergency_phone,''),30),'pending',false)
 on conflict(user_id) do update set
  full_name=excluded.full_name,phone=excluded.phone,address=excluded.address,state=excluded.state,city=excluded.city,operating_area=excluded.operating_area,
  vehicle_type=excluded.vehicle_type,vehicle_make=excluded.vehicle_make,vehicle_model=excluded.vehicle_model,vehicle_colour=excluded.vehicle_colour,vehicle_registration=excluded.vehicle_registration,
  emergency_name=excluded.emergency_name,emergency_phone=excluded.emergency_phone,
  status=case when delivery_partners.status='approved' then 'approved' else 'pending' end,online=false,rejection_reason=null,updated_at=now()
 returning * into v;
 return v;
end $$;
revoke all on function public.apply_delivery_partner(text,text,text,text,text,text,text,text,text,text,text,text,text) from public;
grant execute on function public.apply_delivery_partner(text,text,text,text,text,text,text,text,text,text,text,text,text) to authenticated;

create or replace function public.set_delivery_partner_online(p_online boolean)
returns boolean language plpgsql security definer set search_path=pg_catalog,public,auth as $$
begin
 update public.delivery_partners set online=coalesce(p_online,false),last_seen_at=now(),updated_at=now()
 where user_id=auth.uid() and status='approved';
 if not found then raise exception 'Your Delivery Partner account is not approved'; end if;
 return p_online;
end $$;
revoke all on function public.set_delivery_partner_online(boolean) from public;
grant execute on function public.set_delivery_partner_online(boolean) to authenticated;

create or replace function public.accept_delivery_request(p_request_id uuid)
returns public.delivery_assignments language plpgsql security definer set search_path=pg_catalog,public,auth as $$
declare p public.delivery_partners; r public.delivery_requests; a public.delivery_assignments;
begin
 select * into p from public.delivery_partners where user_id=auth.uid() and status='approved' and online=true for update;
 if not found then raise exception 'Go online with an approved Delivery Partner account first'; end if;
 select * into r from public.delivery_requests where id=p_request_id and status='available' and city=p.city and state=p.state for update;
 if not found then raise exception 'This delivery is no longer available'; end if;
 insert into public.delivery_assignments(request_id,rider_id,status) values(r.id,auth.uid(),'accepted') returning * into a;
 update public.delivery_requests set status='assigned',updated_at=now() where id=r.id;
 insert into public.delivery_events(assignment_id,actor_id,event,note) values(a.id,auth.uid(),'accepted','Delivery accepted by rider');
 return a;
end $$;
revoke all on function public.accept_delivery_request(uuid) from public;
grant execute on function public.accept_delivery_request(uuid) to authenticated;

create or replace function public.update_delivery_status(p_assignment_id uuid,p_status text)
returns public.delivery_assignments language plpgsql security definer set search_path=pg_catalog,public,auth as $$
declare a public.delivery_assignments; r public.delivery_requests;
begin
 if p_status not in ('at_pickup','picked_up','on_the_way','arrived','delivered','failed') then raise exception 'Invalid delivery status'; end if;
 select * into a from public.delivery_assignments where id=p_assignment_id and rider_id=auth.uid() for update;
 if not found then raise exception 'Delivery not found'; end if;
 if a.status in ('delivered','cancelled','failed') then raise exception 'This delivery is already closed'; end if;
 if p_status='picked_up' and a.status not in ('accepted','at_pickup') then raise exception 'Confirm pickup after arriving at the vendor'; end if;
 if p_status='on_the_way' and a.status not in ('picked_up','on_the_way') then raise exception 'Confirm collection first'; end if;
 if p_status='delivered' and a.status not in ('arrived','on_the_way') then raise exception 'Confirm arrival before completing delivery'; end if;
 update public.delivery_assignments set status=p_status,updated_at=now(),
  picked_up_at=case when p_status='picked_up' then now() else picked_up_at end,
  delivered_at=case when p_status='delivered' then now() else delivered_at end
 where id=a.id returning * into a;
 update public.delivery_requests set status=p_status,updated_at=now() where id=a.request_id;
 insert into public.delivery_events(assignment_id,actor_id,event) values(a.id,auth.uid(),p_status);
 if p_status='delivered' then update public.delivery_partners set completed_trips=completed_trips+1,updated_at=now() where user_id=auth.uid(); end if;
 return a;
end $$;
revoke all on function public.update_delivery_status(uuid,text) from public;
grant execute on function public.update_delivery_status(uuid,text) to authenticated;

create or replace function public.save_delivery_location(p_assignment_id uuid,p_lat double precision,p_lng double precision,p_accuracy double precision default null,p_heading double precision default null,p_speed double precision default null)
returns void language plpgsql security definer set search_path=pg_catalog,public,auth as $$
begin
 if p_lat not between -90 and 90 or p_lng not between -180 and 180 then raise exception 'Invalid location'; end if;
 if not exists(select 1 from public.delivery_assignments where id=p_assignment_id and rider_id=auth.uid() and status in ('accepted','at_pickup','picked_up','on_the_way','arrived')) then raise exception 'Active delivery not found'; end if;
 insert into public.delivery_locations(assignment_id,rider_id,lat,lng,accuracy_m,heading,speed_mps,recorded_at)
 values(p_assignment_id,auth.uid(),p_lat,p_lng,p_accuracy,p_heading,p_speed,now())
 on conflict(assignment_id) do update set lat=excluded.lat,lng=excluded.lng,accuracy_m=excluded.accuracy_m,heading=excluded.heading,speed_mps=excluded.speed_mps,recorded_at=now();
end $$;
revoke all on function public.save_delivery_location(uuid,double precision,double precision,double precision,double precision,double precision) from public;
grant execute on function public.save_delivery_location(uuid,double precision,double precision,double precision,double precision,double precision) to authenticated;

-- Create a delivery request when a vendor marks an order item ready. One request per order/vendor pickup.
create or replace function public.kampza_create_delivery_request_on_ready()
returns trigger language plpgsql security definer set search_path=pg_catalog,public as $$
declare o public.orders; v public.vendors;
begin
 if new.status='ready' and (tg_op='INSERT' or old.status is distinct from new.status) then
  select * into o from public.orders where id=new.order_id;
  select * into v from public.vendors where user_id=new.vendor_id;
  insert into public.delivery_requests(order_id,vendor_id,buyer_id,pickup_address,dropoff_address,state,city,delivery_fee,rider_earning,status)
  values(o.id,new.vendor_id,o.buyer_id,coalesce(v.location,'Vendor pickup'),coalesce(o.delivery_address,o.address,'Customer destination'),
   coalesce(nullif(split_part(coalesce(o.delivery_address,o.address,''),',',2),''),'Nigeria'),
   coalesce(nullif(split_part(coalesce(o.delivery_address,o.address,''),',',1),''),'Nationwide'),
   coalesce(o.delivery_fee,0),coalesce(o.delivery_fee,0),'available')
  on conflict(order_id,vendor_id) do update set updated_at=now()
  where public.delivery_requests.status='available';
 end if;
 return new;
end $$;
drop trigger if exists kampza_delivery_request_on_ready on public.order_items;
create trigger kampza_delivery_request_on_ready after insert or update of status on public.order_items
for each row execute function public.kampza_create_delivery_request_on_ready();

-- Add delivery tables to realtime publication when it exists.
do $$ begin
 if exists(select 1 from pg_publication where pubname='supabase_realtime') then
  begin alter publication supabase_realtime add table public.delivery_locations; exception when duplicate_object then null; end;
  begin alter publication supabase_realtime add table public.delivery_assignments; exception when duplicate_object then null; end;
  begin alter publication supabase_realtime add table public.delivery_requests; exception when duplicate_object then null; end;
 end if;
end $$;
