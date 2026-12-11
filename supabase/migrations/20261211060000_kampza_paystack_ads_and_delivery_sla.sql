-- KAMPZA Paystack marketplace settlement, flat platform fee, delivery SLA and homepage advertising.
-- This migration is also the reproducible source for the live schema changes applied during implementation.

alter table public.vendors
  add column if not exists paystack_subaccount_code text,
  add column if not exists paystack_subaccount_id bigint,
  add column if not exists paystack_subaccount_created_at timestamptz,
  add column if not exists paystack_subaccount_status text not null default 'not_created';

alter table public.orders
  add column if not exists service_fee numeric(14,2) not null default 100,
  add column if not exists payment_status text not null default 'unpaid',
  add column if not exists paystack_reference text,
  add column if not exists payment_paid_at timestamptz,
  add column if not exists delivery_due_at timestamptz;
alter table public.orders alter column service_fee set default 100;
create unique index if not exists orders_paystack_reference_uidx
  on public.orders(paystack_reference) where paystack_reference is not null;

alter table public.settings
  add column if not exists service_fee numeric(14,2) not null default 100,
  add column if not exists delivery_days integer not null default 3,
  add column if not exists exclude_weekends boolean not null default true;

create table if not exists public.paystack_payments (
  id uuid primary key default gen_random_uuid(),
  order_id uuid not null references public.orders(id) on delete cascade,
  buyer_id uuid not null,
  reference text not null unique,
  amount numeric(14,2) not null check (amount > 0),
  currency text not null default 'NGN',
  status text not null default 'pending' check (status in ('pending','success','failed','reversed')),
  authorization_url text,
  gateway_response jsonb,
  paid_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index if not exists paystack_payments_order_idx on public.paystack_payments(order_id,created_at desc);
alter table public.paystack_payments enable row level security;
drop policy if exists paystack_payments_owner_read on public.paystack_payments;
create policy paystack_payments_owner_read on public.paystack_payments
  for select to authenticated using (buyer_id=auth.uid() or public.is_admin());

create table if not exists public.advertising_campaigns (
  id uuid primary key default gen_random_uuid(),
  title text not null,
  headline text not null,
  description text,
  image_url text not null,
  destination_url text,
  placement text not null default 'home_carousel' check (placement in ('home_carousel')),
  campaign_type text not null default 'platform' check (campaign_type in ('platform','sponsored')),
  sponsor_vendor_id uuid references public.vendors(user_id) on delete set null,
  starts_at timestamptz not null,
  ends_at timestamptz not null,
  display_order integer not null default 100,
  active boolean not null default false,
  created_by uuid,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint advertising_campaign_dates check (ends_at > starts_at)
);
create index if not exists advertising_campaigns_live_idx
  on public.advertising_campaigns(active,starts_at,ends_at,display_order);
create table if not exists public.advertising_events (
  id bigint generated always as identity primary key,
  campaign_id uuid not null references public.advertising_campaigns(id) on delete cascade,
  event_type text not null check (event_type in ('impression','click')),
  session_key text,
  created_at timestamptz not null default now()
);
create index if not exists advertising_events_campaign_idx
  on public.advertising_events(campaign_id,event_type,created_at desc);
alter table public.advertising_campaigns enable row level security;
alter table public.advertising_events enable row level security;
drop policy if exists advertising_campaigns_live_read on public.advertising_campaigns;
create policy advertising_campaigns_live_read on public.advertising_campaigns
  for select to anon,authenticated using (active=true and starts_at<=now() and ends_at>now());
drop policy if exists advertising_events_insert on public.advertising_events;
create policy advertising_events_insert on public.advertising_events
  for insert to anon,authenticated with check (true);
drop policy if exists advertising_events_admin_read on public.advertising_events;
create policy advertising_events_admin_read on public.advertising_events
  for select to authenticated using (public.is_admin());

create or replace function public.kampza_add_business_days(p_start timestamptz,p_days integer,p_exclude_weekends boolean default true)
returns timestamptz language plpgsql immutable
set search_path=pg_catalog,public
as $$
declare d date:=(p_start at time zone 'Africa/Lagos')::date; n integer:=0;
begin
 if p_days is null or p_days<1 or p_days>30 then raise exception 'Delivery days must be between 1 and 30'; end if;
 while n<p_days loop
  d:=d+1;
  if not p_exclude_weekends or extract(isodow from d)<6 then n:=n+1; end if;
 end loop;
 return (d+time '23:59:59') at time zone 'Africa/Lagos';
end $$;

create or replace function public.place_order(
 p_items jsonb,p_pay text,p_phone text,p_address text,p_key text default null
) returns jsonb language plpgsql security definer
set search_path=pg_catalog,public,auth
as $$
declare
 uid uuid:=auth.uid(); x jsonb; p public.products%rowtype; q integer;
 sub numeric(14,2):=0; delivery numeric(14,2):=0; service numeric(14,2):=100;
 total numeric(14,2); code text; oid uuid; lines jsonb:='[]'::jsonb;
 ln jsonb; chosen jsonb; k text; val text; allowed jsonb; days integer:=3; weekends boolean:=true;
 due timestamptz; existing public.orders%rowtype;
begin
 if uid is null then raise exception 'AUTH'; end if;
 if jsonb_typeof(p_items)<>'array' or jsonb_array_length(p_items)=0 then raise exception 'EMPTY'; end if;
 if p_pay not in ('cod','transfer','paystack') then raise exception 'Invalid payment method'; end if;
 if length(coalesce(p_phone,''))<7 or length(coalesce(p_address,''))<5 then raise exception 'BAD_DETAILS'; end if;
 if p_key is not null then
  select * into existing from public.orders where buyer_id=uid and idempotency_key=p_key;
  if found then return jsonb_build_object('id',existing.id,'code',existing.code,'total',existing.total,'subtotal',existing.subtotal,'delivery_fee',existing.delivery_fee,'service_fee',existing.service_fee,'delivery_due_at',existing.delivery_due_at); end if;
 end if;
 select coalesce(delivery_fee,0),coalesce(service_fee,100),coalesce(delivery_days,3),coalesce(exclude_weekends,true)
 into delivery,service,days,weekends from public.settings where id=1;
 if service<0 or service>10000 then raise exception 'Invalid KAMPZA service fee'; end if;
 if days<1 or days>30 then raise exception 'Invalid delivery window'; end if;
 for x in select value from jsonb_array_elements(p_items) loop
  q:=coalesce(nullif(x->>'qty','')::integer,nullif(x->>'q','')::integer,0);
  if q<1 or q>100 then raise exception 'Invalid item quantity'; end if;
  select * into p from public.products where id=(x->>'id')::uuid and active=true for update;
  if not found then raise exception 'UNAVAILABLE'; end if;
  if p.vendor_id=uid then raise exception 'You cannot buy your own product'; end if;
  if p.stock<q then raise exception 'OUT_OF_STOCK: %',p.name; end if;
  chosen:=coalesce(x->'variant','{}'::jsonb);
  if jsonb_typeof(chosen)<>'object' then raise exception 'Invalid product options'; end if;
  allowed:=coalesce(p.specs->'__variants','{}'::jsonb);
  for k,val in select key,value from jsonb_each_text(chosen) loop
   if not (allowed?k) or not exists(select 1 from jsonb_array_elements_text(allowed->k) as opt(value) where opt.value=val) then
    raise exception 'Invalid option for %',p.name;
   end if;
  end loop;
  for k in select key from jsonb_each(allowed) loop
   if not (chosen?k) then raise exception 'Please choose % for %',k,p.name; end if;
  end loop;
  sub:=sub+(p.price*q);
  lines:=lines||jsonb_build_array(jsonb_build_object('product_id',p.id,'vendor_id',p.vendor_id,'name',p.name,'price',p.price,'qty',q,'variant',chosen,'payout',round(p.price*q,2)));
 end loop;
 if sub<=0 then raise exception 'Invalid order total'; end if;
 total:=sub+delivery+service;
 due:=public.kampza_add_business_days(now(),days,weekends);
 code:='KZ'||to_char(now() at time zone 'Africa/Lagos','YYMMDD')||upper(substr(replace(gen_random_uuid()::text,'-',''),1,8));
 insert into public.orders(code,buyer_id,phone,address,delivery_address,pay_method,paid,payment_status,status,delivery_fee,service_fee,subtotal,total,idempotency_key,delivery_due_at)
 values(code,uid,p_phone,p_address,p_address,p_pay,false,
  case when p_pay='paystack' then 'unpaid' when p_pay='transfer' then 'pending_manual' else 'cash_on_delivery' end,
  'processing',delivery,service,sub,total,p_key,due) returning id into oid;
 for ln in select value from jsonb_array_elements(lines) loop
  insert into public.order_items(order_id,vendor_id,product_id,name,price,qty,payout,status,pay_status,payment_receipt,buyer_id,variant)
  values(oid,(ln->>'vendor_id')::uuid,(ln->>'product_id')::uuid,ln->>'name',(ln->>'price')::numeric,(ln->>'qty')::integer,(ln->>'payout')::numeric,'processing',
   case when p_pay in ('transfer','paystack') then 'unpaid' else 'not_required' end,null,uid,ln->'variant');
  update public.products set stock=stock-(ln->>'qty')::integer,updated_at=now() where id=(ln->>'product_id')::uuid;
 end loop;
 insert into public.order_events(order_code,status,note) values(code,'processing','Order placed');
 return jsonb_build_object('id',oid,'code',code,'total',total,'subtotal',sub,'delivery_fee',delivery,'service_fee',service,'delivery_due_at',due);
exception when unique_violation then
 if p_key is not null then
  select * into existing from public.orders where buyer_id=uid and idempotency_key=p_key;
  if found then return jsonb_build_object('id',existing.id,'code',existing.code,'total',existing.total,'subtotal',existing.subtotal,'delivery_fee',existing.delivery_fee,'service_fee',existing.service_fee,'delivery_due_at',existing.delivery_due_at); end if;
 end if;
 raise;
end $$;

create or replace function public.kampza_reset_vendor_paystack_subaccount_on_bank_change()
returns trigger language plpgsql security definer set search_path=pg_catalog,public as $$
begin
 if (new.bank_name is distinct from old.bank_name or new.account_number is distinct from old.account_number)
    and new.payout_verified is not true then
  new.bank_code:=null;new.payout_verified:=false;new.payout_verified_at:=null;
  new.paystack_subaccount_code:=null;new.paystack_subaccount_id:=null;
  new.paystack_subaccount_created_at:=null;new.paystack_subaccount_status:='not_created';
 end if;
 return new;
end $$;
drop trigger if exists kampza_vendor_paystack_bank_change on public.vendors;
create trigger kampza_vendor_paystack_bank_change before update of bank_name,account_number on public.vendors
for each row execute function public.kampza_reset_vendor_paystack_subaccount_on_bank_change();

create or replace function public.admin_worker_approve_vendor(p_user uuid,p_status text)
returns void language plpgsql security definer
set search_path=pg_catalog,public,auth
as $$
declare v public.vendors%rowtype;
begin
 if auth.role() is distinct from 'service_role' then raise exception 'Not authorized'; end if;
 if p_status not in ('approved','pending','suspended','rejected') then raise exception 'Invalid vendor status'; end if;
 select * into v from public.vendors where user_id=p_user for update;
 if not found then raise exception 'Vendor not found'; end if;
 if p_status='approved' and (
   not coalesce(v.payout_verified,false)
   or v.paystack_subaccount_status is distinct from 'active'
   or left(coalesce(v.paystack_subaccount_code,''),5)<>'ACCT_'
 ) then raise exception 'Vendor must verify bank details and complete Paystack subaccount setup before approval'; end if;
 update public.vendors set status=p_status,updated_at=now() where user_id=p_user;
 insert into public.admin_audit_log(actor_role,action,target_table,target_id,details)
 values('owner','vendor_status_changed','vendors',p_user::text,jsonb_build_object('status',p_status));
end $$;

create or replace function public.admin_worker_vendor_directory()
returns jsonb language sql stable security definer
set search_path=pg_catalog,public,auth
as $$
 select coalesce(jsonb_agg(jsonb_build_object(
  'id',v.id,'user_id',v.user_id,
  'vendor_name',coalesce(nullif(u.raw_user_meta_data->>'full_name',''),nullif(u.raw_user_meta_data->>'name',''),nullif(u.raw_user_meta_data->>'display_name',''),'Vendor'),
  'email',u.email,'business_name',v.business_name,'vendor_type',v.vendor_type,'category',v.category,
  'location',v.location,'phone',v.phone,'description',v.description,'store_image_url',v.store_image_url,
  'status',v.status,'payout_verified',v.payout_verified,'bank_name',v.bank_name,'account_name',v.account_name,
  'account_number',v.account_number,'paystack_subaccount_status',v.paystack_subaccount_status,
  'paystack_subaccount_code',v.paystack_subaccount_code,'wallet_setup_status',v.wallet_setup_status,
  'created_at',v.created_at,'rejection_reason',v.rejection_reason
 ) order by v.created_at desc),'[]'::jsonb)
 from public.vendors v left join auth.users u on u.id=v.user_id
 where auth.role()='service_role';
$$;
