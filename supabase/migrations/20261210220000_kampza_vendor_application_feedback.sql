-- Vendor application feedback for clear rejection and safe resubmission.
alter table public.vendors
 add column if not exists rejection_reason text;

create or replace function public.apply_vendor(
 p_business_name text,p_category text,p_location text,p_description text,p_phone text,
 p_bank_name text,p_account_number text,p_account_name text
) returns void language plpgsql security definer
set search_path=pg_catalog,public,auth
as $$
begin
 if auth.uid() is null then raise exception 'Authentication required'; end if;
 insert into vendors(user_id,status,business_name,category,location,description,phone,bank_name,account_number,account_name,bank_code,payout_verified,payout_verified_at,rejection_reason)
 values(auth.uid(),'pending',left(trim(p_business_name),60),left(trim(p_category),80),left(trim(p_location),120),
 left(coalesce(p_description,''),500),left(coalesce(p_phone,''),30),left(trim(p_bank_name),120),
 left(trim(p_account_number),10),left(coalesce(trim(p_account_name),''),120),null,false,null,null)
 on conflict(user_id) do update set
 status=case when vendors.status='approved' then vendors.status else 'pending' end,
 business_name=excluded.business_name,category=excluded.category,location=excluded.location,
 description=excluded.description,phone=excluded.phone,bank_name=excluded.bank_name,
 account_number=excluded.account_number,account_name=excluded.account_name,
 bank_code=null,payout_verified=false,payout_verified_at=null,rejection_reason=null,updated_at=now();
end $$;
