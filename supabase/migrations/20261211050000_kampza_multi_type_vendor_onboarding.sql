-- KAMPZA multi-type vendor onboarding.
alter table public.vendors
  add column if not exists vendor_type text not null default 'product';
update public.vendors set vendor_type='product' where vendor_type is null or vendor_type not in ('product','food','service');
alter table public.vendors drop constraint if exists vendors_vendor_type_check;
alter table public.vendors add constraint vendors_vendor_type_check check (vendor_type in ('product','food','service'));

create or replace function public.apply_vendor(
 p_business_name text,p_category text,p_location text,p_description text,p_phone text,
 p_bank_name text,p_account_number text,p_account_name text,p_vendor_type text default 'product'
) returns void language plpgsql security definer
set search_path=pg_catalog,public,auth
as $$
declare
 v_type text := lower(coalesce(nullif(trim(p_vendor_type),''),'product'));
begin
 if auth.uid() is null then raise exception 'Authentication required'; end if;
 if v_type not in ('product','food','service') then raise exception 'Choose a valid business type'; end if;
 if length(trim(coalesce(p_business_name,''))) < 2 then raise exception 'Enter your business name'; end if;
 if length(trim(coalesce(p_category,''))) < 2 then raise exception 'Choose a business category'; end if;
 insert into public.vendors(user_id,status,business_name,category,vendor_type,location,description,phone,bank_name,account_number,account_name,bank_code,payout_verified,payout_verified_at,rejection_reason)
 values(auth.uid(),'pending',left(trim(p_business_name),60),left(trim(p_category),80),v_type,left(trim(p_location),120),
 left(coalesce(p_description,''),500),left(coalesce(p_phone,''),30),left(trim(p_bank_name),120),
 left(trim(p_account_number),10),left(coalesce(trim(p_account_name),''),120),null,false,null,null)
 on conflict(user_id) do update set
 status=case when public.vendors.status='approved' then public.vendors.status else 'pending' end,
 business_name=excluded.business_name,category=excluded.category,vendor_type=excluded.vendor_type,location=excluded.location,
 description=excluded.description,phone=excluded.phone,bank_name=excluded.bank_name,
 account_number=excluded.account_number,account_name=excluded.account_name,
 bank_code=null,payout_verified=false,payout_verified_at=null,rejection_reason=null,updated_at=now();
end $$;
revoke all on function public.apply_vendor(text,text,text,text,text,text,text,text,text) from public,anon;
grant execute on function public.apply_vendor(text,text,text,text,text,text,text,text,text) to authenticated;