
alter table public.vendors
 add column if not exists bank_code text,
 add column if not exists payout_verified boolean not null default false,
 add column if not exists payout_verified_at timestamptz;

drop policy if exists vendors_owner_update on public.vendors;

create or replace function public.vendor_update_profile(
 p_business_name text,p_category text,p_location text,p_description text,p_phone text,
 p_bank_name text,p_account_number text,p_account_name text
) returns void language plpgsql security definer
set search_path=pg_catalog,public,auth
as $$
declare old public.vendors%rowtype;
begin
 select * into old from public.vendors where user_id=auth.uid() and status='approved' for update;
 if not found then raise exception 'Approved vendor account not found'; end if;
 update public.vendors set
  business_name=left(trim(p_business_name),60),category=left(trim(p_category),80),
  location=left(trim(p_location),120),description=left(coalesce(p_description,''),500),
  phone=left(coalesce(p_phone,''),30),bank_name=left(trim(p_bank_name),120),
  account_number=left(trim(p_account_number),10),account_name=left(coalesce(trim(p_account_name),''),120),
  bank_code=null,payout_verified=false,payout_verified_at=null,updated_at=now()
 where user_id=auth.uid();
end $$;

create or replace function public.apply_vendor(
 p_business_name text,p_category text,p_location text,p_description text,p_phone text,
 p_bank_name text,p_account_number text,p_account_name text
) returns void language plpgsql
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

create or replace function public.register_vendor()
returns void language plpgsql security definer
set search_path = pg_catalog, public, auth
as $$
declare md jsonb; app jsonb;
begin
 if auth.uid() is null then raise exception 'Authentication required'; end if;
 select raw_user_meta_data into md from auth.users where id=auth.uid();
 app:=md->'vendor_application';
 if app is null or coalesce((app->>'accepted_vendor_terms')::boolean,false) is not true then
   raise exception 'Vendor application and accepted terms are required';
 end if;
 insert into public.vendors(user_id,status,business_name,category,location,description,phone,bank_name,account_number,account_name,bank_code,payout_verified)
 values(auth.uid(),'pending',left(app->>'business_name',60),left(app->>'category',80),left(app->>'location',120),
        left(app->>'description',500),coalesce(md->>'phone',app->>'phone'),left(app->>'bank_name',120),left(app->>'account_number',10),null,null,false)
 on conflict(user_id) do nothing;
end $$;

create or replace function public.request_payout(p_amount numeric)
returns uuid language plpgsql security definer
set search_path = pg_catalog, public, auth
as $$
declare v public.vendors%rowtype; bal jsonb; payout_id uuid;
begin
 select * into v from public.vendors where user_id=auth.uid() and status='approved' for update;
 if not found then raise exception 'Approved vendor account required'; end if;
 if not coalesce(v.payout_verified,false) or v.bank_code is null or v.account_name is null then
  raise exception 'Complete and verify your payout bank details first';
 end if;
 if p_amount is null or p_amount<1000 or p_amount<>trunc(p_amount) then raise exception 'Minimum payout is ₦1,000 and amount must be a whole naira value'; end if;
 bal:=public.vendor_balance();
 if p_amount>(bal->>'available')::numeric then raise exception 'Insufficient available vendor balance'; end if;
 insert into public.payouts(vendor_id,amount,status,note) values(auth.uid(),p_amount,'pending','Vendor payout request') returning id into payout_id;
 return payout_id;
end $$;
