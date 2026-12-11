-- KAMPZA delivery partner workspace: schedule, safety, support, rewards, referrals and rider contacts.
alter table public.delivery_partners
 add column if not exists preferred_start_time time,
 add column if not exists preferred_end_time time,
 add column if not exists available_days text[] not null default array['Monday','Tuesday','Wednesday','Thursday','Friday','Saturday','Sunday']::text[],
 add column if not exists delivery_zones text[] not null default '{}'::text[],
 add column if not exists availability_note text,
 add column if not exists referral_code text;

update public.delivery_partners
set referral_code='KZR-'||upper(substr(replace(user_id::text,'-',''),1,8))
where referral_code is null;
create unique index if not exists delivery_partners_referral_code_uidx
 on public.delivery_partners(referral_code) where referral_code is not null;

alter table public.orders add column if not exists delivery_instructions text;
alter table public.delivery_requests add column if not exists delivery_instructions text;

create table if not exists public.delivery_incidents(
 id uuid primary key default gen_random_uuid(),
 rider_id uuid not null references auth.users(id) on delete cascade,
 assignment_id uuid references public.delivery_assignments(id) on delete set null,
 incident_type text not null,
 description text not null,
 location_text text,
 emergency_contacted boolean not null default false,
 status text not null default 'open' check(status in ('open','reviewing','resolved','closed')),
 created_at timestamptz not null default now()
);
alter table public.delivery_incidents enable row level security;
drop policy if exists delivery_incidents_owner_read on public.delivery_incidents;
create policy delivery_incidents_owner_read on public.delivery_incidents for select to authenticated using(rider_id=auth.uid() or public.is_admin());
drop policy if exists delivery_incidents_owner_insert on public.delivery_incidents;
create policy delivery_incidents_owner_insert on public.delivery_incidents for insert to authenticated with check(rider_id=auth.uid() and exists(select 1 from public.delivery_partners dp where dp.user_id=auth.uid()));

create table if not exists public.delivery_support_tickets(
 id uuid primary key default gen_random_uuid(),
 rider_id uuid not null references auth.users(id) on delete cascade,
 assignment_id uuid references public.delivery_assignments(id) on delete set null,
 category text not null,
 subject text not null,
 description text not null,
 status text not null default 'open' check(status in ('open','in_progress','resolved','closed')),
 created_at timestamptz not null default now(),
 updated_at timestamptz not null default now()
);
alter table public.delivery_support_tickets enable row level security;
drop policy if exists delivery_support_owner_read on public.delivery_support_tickets;
create policy delivery_support_owner_read on public.delivery_support_tickets for select to authenticated using(rider_id=auth.uid() or public.is_admin());
drop policy if exists delivery_support_owner_insert on public.delivery_support_tickets;
create policy delivery_support_owner_insert on public.delivery_support_tickets for insert to authenticated with check(rider_id=auth.uid() and exists(select 1 from public.delivery_partners dp where dp.user_id=auth.uid()));

create table if not exists public.delivery_rewards(
 id uuid primary key default gen_random_uuid(),
 rider_id uuid not null references auth.users(id) on delete cascade,
 reward_code text not null,
 title text not null,
 description text,
 amount numeric(14,2) not null default 0,
 status text not null default 'awarded' check(status in ('pending','awarded','paid','revoked')),
 awarded_by uuid,
 created_at timestamptz not null default now(),
 unique(rider_id,reward_code)
);
alter table public.delivery_rewards enable row level security;
drop policy if exists delivery_rewards_owner_read on public.delivery_rewards;
create policy delivery_rewards_owner_read on public.delivery_rewards for select to authenticated using(rider_id=auth.uid() or public.is_admin());

create table if not exists public.delivery_referrals(
 id uuid primary key default gen_random_uuid(),
 referrer_id uuid not null references auth.users(id) on delete cascade,
 referred_user_id uuid not null unique references auth.users(id) on delete cascade,
 referral_code text not null,
 status text not null default 'pending' check(status in ('pending','qualified','rewarded','rejected')),
 created_at timestamptz not null default now(),
 qualified_at timestamptz,
 rewarded_at timestamptz
);
alter table public.delivery_referrals enable row level security;
drop policy if exists delivery_referrals_owner_read on public.delivery_referrals;
create policy delivery_referrals_owner_read on public.delivery_referrals for select to authenticated using(referrer_id=auth.uid() or referred_user_id=auth.uid() or public.is_admin());

create or replace function public.delivery_partner_save_schedule(
 p_start time,p_end time,p_days text[],p_zones text[],p_note text default null
) returns void language plpgsql security definer set search_path=pg_catalog,public,auth
as $$
begin
 if auth.uid() is null then raise exception 'Sign in required'; end if;
 if not exists(select 1 from public.delivery_partners where user_id=auth.uid() and status='approved') then raise exception 'Approved delivery partner account required'; end if;
 if p_start is not null and p_end is not null and p_start=p_end then raise exception 'Start and end times cannot be the same'; end if;
 if coalesce(array_length(p_days,1),0)=0 then raise exception 'Choose at least one available day'; end if;
 update public.delivery_partners set preferred_start_time=p_start,preferred_end_time=p_end,
  available_days=p_days,delivery_zones=coalesce(p_zones,'{}'::text[]),availability_note=nullif(left(coalesce(p_note,''),300),''),
  updated_at=now() where user_id=auth.uid();
end $$;
grant execute on function public.delivery_partner_save_schedule(time,time,text[],text[],text) to authenticated;

create or replace function public.delivery_partner_update_emergency_contact(p_name text,p_phone text)
returns void language plpgsql security definer set search_path=pg_catalog,public,auth
as $$
begin
 if auth.uid() is null then raise exception 'Sign in required'; end if;
 if length(trim(coalesce(p_name,'')))<2 or length(regexp_replace(coalesce(p_phone,''),'[^0-9]','','g'))<7 then raise exception 'Enter a valid emergency contact name and phone number'; end if;
 update public.delivery_partners set emergency_name=left(trim(p_name),100),emergency_phone=left(trim(p_phone),30),updated_at=now()
 where user_id=auth.uid() and status in ('pending','approved','suspended');
 if not found then raise exception 'Delivery partner profile not found'; end if;
end $$;
grant execute on function public.delivery_partner_update_emergency_contact(text,text) to authenticated;

create or replace function public.delivery_partner_assignment_contacts(p_assignment_id uuid)
returns jsonb language plpgsql security definer set search_path=pg_catalog,public,auth
as $$
declare a public.delivery_assignments%rowtype; r public.delivery_requests%rowtype; o public.orders%rowtype; v public.vendors%rowtype;
begin
 if auth.uid() is null then raise exception 'Sign in required'; end if;
 select * into a from public.delivery_assignments where id=p_assignment_id and rider_id=auth.uid();
 if not found then raise exception 'Delivery assignment not found'; end if;
 select * into r from public.delivery_requests where id=a.request_id;
 select * into o from public.orders where id=r.order_id;
 select * into v from public.vendors where user_id=r.vendor_id;
 return jsonb_build_object('order_code',o.code,'customer_phone',o.phone,
  'customer_name',coalesce((select raw_user_meta_data->>'full_name' from auth.users where id=o.buyer_id),'Customer'),
  'vendor_name',v.business_name,'vendor_phone',v.phone,'pickup_address',r.pickup_address,
  'dropoff_address',r.dropoff_address,'delivery_instructions',coalesce(r.delivery_instructions,o.delivery_instructions,''));
end $$;
grant execute on function public.delivery_partner_assignment_contacts(uuid) to authenticated;

create or replace function public.delivery_partner_record_referral(p_code text)
returns void language plpgsql security definer set search_path=pg_catalog,public,auth
as $$
declare ref uuid;
begin
 if auth.uid() is null then raise exception 'Sign in required'; end if;
 if nullif(trim(coalesce(p_code,'')),'') is null then return; end if;
 select user_id into ref from public.delivery_partners where upper(referral_code)=upper(trim(p_code)) and status in ('pending','approved');
 if ref is null then raise exception 'Referral code is not valid'; end if;
 if ref=auth.uid() then raise exception 'You cannot use your own referral code'; end if;
 if not exists(select 1 from public.delivery_partners where user_id=auth.uid()) then raise exception 'Submit your delivery application before using a referral code'; end if;
 insert into public.delivery_referrals(referrer_id,referred_user_id,referral_code)
 values(ref,auth.uid(),upper(trim(p_code)))
 on conflict(referred_user_id) do nothing;
end $$;
grant execute on function public.delivery_partner_record_referral(text) to authenticated;

create or replace function public.delivery_partner_referral_qualification()
returns trigger language plpgsql security definer set search_path=pg_catalog,public as $$
begin
 if new.status='approved' and old.status is distinct from 'approved' then
  update public.delivery_referrals set status='qualified',qualified_at=now()
  where referred_user_id=new.user_id and status='pending';
 end if;
 return new;
end $$;
drop trigger if exists delivery_partner_referral_qualification on public.delivery_partners;
create trigger delivery_partner_referral_qualification after update of status on public.delivery_partners
for each row execute function public.delivery_partner_referral_qualification();