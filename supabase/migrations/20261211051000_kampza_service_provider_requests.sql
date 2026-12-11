-- KAMPZA service-provider request and booking workflow.
create table if not exists public.service_requests (
 id uuid primary key default gen_random_uuid(),
 customer_id uuid not null references auth.users(id) on delete cascade,
 vendor_id uuid not null references auth.users(id) on delete cascade,
 product_id uuid references public.products(id) on delete set null,
 service_name text not null,
 customer_phone text not null,
 location text not null,
 details text not null,
 preferred_at text,
 budget numeric(12,2),
 status text not null default 'pending' check(status in ('pending','accepted','scheduled','in_progress','completed','declined','cancelled')),
 provider_note text,
 created_at timestamptz not null default now(),
 updated_at timestamptz not null default now()
);
create index if not exists service_requests_vendor_created_idx on public.service_requests(vendor_id,created_at desc);
create index if not exists service_requests_customer_created_idx on public.service_requests(customer_id,created_at desc);
alter table public.service_requests enable row level security;
drop policy if exists service_requests_participant_read on public.service_requests;
create policy service_requests_participant_read on public.service_requests for select to authenticated using (customer_id=auth.uid() or vendor_id=auth.uid());
revoke all on public.service_requests from anon,authenticated;
grant select on public.service_requests to authenticated;

create or replace function public.create_service_request(p_product_id uuid,p_location text,p_phone text,p_details text,p_preferred_at text default null,p_budget numeric default null)
returns uuid language plpgsql security definer set search_path=pg_catalog,public,auth as $$
declare v_product public.products%rowtype; v_vendor public.vendors%rowtype; v_id uuid;
begin
 if auth.uid() is null then raise exception 'Sign in required'; end if;
 if length(trim(coalesce(p_location,'')))<4 then raise exception 'Enter a service location'; end if;
 if length(regexp_replace(coalesce(p_phone,''),'[^0-9]','','g'))<10 then raise exception 'Enter a valid contact phone number'; end if;
 if length(trim(coalesce(p_details,'')))<5 then raise exception 'Describe the service you need'; end if;
 select * into v_product from public.products where id=p_product_id and active=true;
 if not found then raise exception 'This service listing is no longer available'; end if;
 select * into v_vendor from public.vendors where user_id=v_product.vendor_id and status='approved';
 if not found or v_vendor.vendor_type<>'service' then raise exception 'This provider is not accepting service requests'; end if;
 insert into public.service_requests(customer_id,vendor_id,product_id,service_name,customer_phone,location,details,preferred_at,budget)
 values(auth.uid(),v_product.vendor_id,v_product.id,v_product.name,left(trim(p_phone),30),left(trim(p_location),300),left(trim(p_details),2000),left(coalesce(p_preferred_at,''),120),case when p_budget>0 then least(p_budget,100000000) else null end)
 returning id into v_id;
 return v_id;
end $$;
create or replace function public.vendor_update_service_request(p_request_id uuid,p_status text,p_provider_note text default null)
returns void language plpgsql security definer set search_path=pg_catalog,public,auth as $$
begin
 if auth.uid() is null then raise exception 'Authentication required'; end if;
 if p_status not in ('accepted','scheduled','in_progress','completed','declined') then raise exception 'Invalid service request status'; end if;
 update public.service_requests set status=p_status,provider_note=case when p_provider_note is null then provider_note else left(p_provider_note,1000) end,updated_at=now()
 where id=p_request_id and vendor_id=auth.uid() and status not in ('completed','declined','cancelled');
 if not found then raise exception 'Service request not found or no longer updateable'; end if;
end $$;
revoke all on function public.create_service_request(uuid,text,text,text,text,numeric) from public,anon;
grant execute on function public.create_service_request(uuid,text,text,text,text,numeric) to authenticated;
revoke all on function public.vendor_update_service_request(uuid,text,text) from public,anon;
grant execute on function public.vendor_update_service_request(uuid,text,text) to authenticated;