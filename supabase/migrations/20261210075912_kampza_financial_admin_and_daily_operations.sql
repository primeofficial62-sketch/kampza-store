
create schema if not exists kampza_private;
revoke all on schema kampza_private from public, anon, authenticated;

create table if not exists kampza_private.admin_members (
  id uuid primary key default gen_random_uuid(),
  user_id uuid unique,
  email text not null unique,
  role text not null check (role in ('owner','manager','finance','operations','support','marketing')),
  active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create unique index if not exists kampza_one_active_owner
  on kampza_private.admin_members ((role)) where role='owner' and active=true;

create table if not exists kampza_private.daily_open_log (
  user_id uuid not null,
  open_date date not null,
  created_at timestamptz not null default now(),
  primary key(user_id,open_date)
);
create table if not exists kampza_private.daily_open_users (
  user_id uuid primary key,
  first_open_at timestamptz not null default now()
);
create table if not exists kampza_private.seasonal_campaigns (
  id uuid primary key default gen_random_uuid(),
  title text not null,
  body text not null,
  starts_at timestamptz not null,
  ends_at timestamptz not null,
  active boolean not null default true,
  created_at timestamptz not null default now(),
  check(ends_at>starts_at)
);
create table if not exists kampza_private.account_deletion_requests (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null,
  email text,
  status text not null default 'pending' check(status in ('pending','processing','completed','rejected')),
  created_at timestamptz not null default now(),
  completed_at timestamptz
);

alter table public.orders
  add column if not exists subtotal numeric(14,2) not null default 0,
  add column if not exists idempotency_key text,
  add column if not exists refunded_total numeric(14,2) not null default 0,
  add column if not exists location_lat double precision,
  add column if not exists location_lng double precision,
  add column if not exists location_accuracy double precision,
  add column if not exists location_source text;
create unique index if not exists orders_buyer_idempotency_unique
  on public.orders(buyer_id,idempotency_key) where idempotency_key is not null;
create unique index if not exists wallet_tx_reference_unique
  on public.wallet_tx(reference) where reference is not null;
alter table public.order_items alter column status set default 'processing';
alter table public.order_items alter column pay_status set default 'unpaid';

create or replace function kampza_private.current_admin_role()
returns text language sql stable security definer
set search_path = pg_catalog, public, auth, kampza_private
as $$
  select m.role
  from kampza_private.admin_members m
  join auth.users u on u.id=auth.uid()
  where m.active=true
    and (m.user_id=auth.uid() or (lower(m.email)=lower(u.email) and u.email_confirmed_at is not null))
  order by case m.role when 'owner' then 1 when 'manager' then 2 when 'finance' then 3 else 4 end
  limit 1
$$;
revoke all on function kampza_private.current_admin_role() from public, anon, authenticated;

create or replace function public.is_admin()
returns boolean language sql stable security definer
set search_path = pg_catalog, public, auth, kampza_private
as $$ select kampza_private.current_admin_role() is not null $$;
create or replace function public.admin_role()
returns text language sql stable security definer
set search_path = pg_catalog, public, auth, kampza_private
as $$ select coalesce(kampza_private.current_admin_role(),'') $$;

create or replace function public.admin_list_staff()
returns jsonb language plpgsql stable security definer
set search_path = pg_catalog, public, auth, kampza_private
as $$
declare r text; out_json jsonb;
begin
 r:=kampza_private.current_admin_role();
 if r is distinct from 'owner' then raise exception 'Owner role required'; end if;
 select coalesce(jsonb_agg(jsonb_build_object('id',id,'user_id',user_id,'email',email,'role',role,'active',active,'created_at',created_at) order by created_at desc),'[]'::jsonb)
 into out_json from kampza_private.admin_members;
 return out_json;
end $$;

create or replace function public.admin_set_role(p_email text,p_role text,p_active boolean default true)
returns void language plpgsql security definer
set search_path = pg_catalog, public, auth, kampza_private
as $$
declare r text;
begin
 r:=kampza_private.current_admin_role();
 if r is distinct from 'owner' then raise exception 'Owner role required'; end if;
 if p_email is null or length(trim(p_email))<5 or position('@' in p_email)=0 then raise exception 'A valid email is required'; end if;
 if p_role not in ('owner','manager','finance','operations','support','marketing') then raise exception 'Invalid admin role'; end if;
 insert into kampza_private.admin_members(email,role,active)
 values(lower(trim(p_email)),p_role,coalesce(p_active,true))
 on conflict(email) do update set role=excluded.role,active=excluded.active,updated_at=now();
 insert into public.admin_audit_log(actor_role,actor_id,action,target_table,target_id,details)
 values(r,auth.uid(),'admin_role_set','admin_members',lower(trim(p_email)),jsonb_build_object('role',p_role,'active',p_active));
end $$;

create or replace function public.admin_users()
returns jsonb language plpgsql stable security definer
set search_path = pg_catalog, public, auth, kampza_private
as $$
declare r text; out_json jsonb;
begin
 r:=kampza_private.current_admin_role();
 if r not in ('owner','manager','finance','operations','support') then raise exception 'Admin access required'; end if;
 select coalesce(jsonb_agg(jsonb_build_object(
   'id',u.id,'email',u.email,
   'name',coalesce(nullif(u.raw_user_meta_data->>'full_name',''),nullif(u.raw_user_meta_data->>'name',''),trim(coalesce(u.raw_user_meta_data->>'first_name','')||' '||coalesce(u.raw_user_meta_data->>'last_name',''))),
   'joined',u.created_at,'balance',coalesce(w.balance,0)
 ) order by u.created_at desc),'[]'::jsonb)
 into out_json from auth.users u left join public.wallets w on w.user_id=u.id;
 return out_json;
end $$;

create or replace function public.log_admin(p_action text,p_table text,p_target text,p_details jsonb default '{}'::jsonb)
returns void language plpgsql security definer
set search_path = pg_catalog, public, auth, kampza_private
as $$
declare r text;
begin
 r:=kampza_private.current_admin_role();
 if r is null then raise exception 'Admin access required'; end if;
 insert into public.admin_audit_log(actor_role,actor_id,action,target_table,target_id,details)
 values(r,auth.uid(),left(coalesce(p_action,'admin_action'),120),left(p_table,80),left(p_target,200),coalesce(p_details,'{}'::jsonb));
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
 insert into public.vendors(user_id,status,business_name,category,location,description,phone,bank_name,account_number,account_name)
 values(auth.uid(),'pending',left(app->>'business_name',60),left(app->>'category',80),left(app->>'location',120),
        left(app->>'description',500),coalesce(md->>'phone',app->>'phone'),left(app->>'bank_name',120),left(app->>'account_number',10),null)
 on conflict(user_id) do nothing;
end $$;

create or replace function public.place_order(p_items jsonb,p_pay text,p_phone text,p_address text,p_key text default null)
returns jsonb language plpgsql security definer
set search_path = pg_catalog, public, auth
as $$
declare
 uid uuid:=auth.uid(); x jsonb; p public.products%rowtype;
 q integer; sub numeric(14,2):=0; fee numeric(14,2):=0; total numeric(14,2);
 comm_pct numeric(6,3):=0; code text; oid uuid; lines jsonb:='[]'::jsonb; ln jsonb;
 existing public.orders%rowtype;
begin
 if uid is null then raise exception 'AUTH'; end if;
 if jsonb_typeof(p_items)<>'array' or jsonb_array_length(p_items)=0 then raise exception 'EMPTY'; end if;
 if p_pay not in ('cod','transfer') then raise exception 'Invalid payment method'; end if;
 if length(coalesce(p_phone,''))<7 or length(coalesce(p_address,''))<5 then raise exception 'BAD_DETAILS'; end if;
 if p_key is not null then
  select * into existing from public.orders where buyer_id=uid and idempotency_key=p_key;
  if found then return jsonb_build_object('id',existing.id,'code',existing.code,'total',existing.total,'subtotal',existing.subtotal,'delivery_fee',existing.delivery_fee); end if;
 end if;
 select coalesce(delivery_fee,0),coalesce(commission_pct,0) into fee,comm_pct from public.settings where id=1;
 if comm_pct<0 or comm_pct>50 then raise exception 'Invalid marketplace commission'; end if;
 for x in select value from jsonb_array_elements(p_items) loop
  q:=coalesce(nullif(x->>'qty','')::integer,nullif(x->>'q','')::integer,0);
  if q<1 or q>100 then raise exception 'Invalid item quantity'; end if;
  select * into p from public.products where id=(x->>'id')::uuid and active=true for update;
  if not found then raise exception 'UNAVAILABLE'; end if;
  if p.vendor_id=uid then raise exception 'You cannot buy your own product'; end if;
  if p.stock<q then raise exception 'OUT_OF_STOCK: %',p.name; end if;
  sub:=sub+(p.price*q);
  lines:=lines||jsonb_build_array(jsonb_build_object(
    'product_id',p.id,'vendor_id',p.vendor_id,'name',p.name,'price',p.price,'qty',q,
    'payout',round((p.price*q)*(1-comm_pct/100),2)
  ));
 end loop;
 if sub<=0 then raise exception 'Invalid order total'; end if;
 total:=sub+fee;
 code:='KZ'||to_char(now() at time zone 'Africa/Lagos','YYMMDD')||upper(substr(replace(gen_random_uuid()::text,'-',''),1,8));
 insert into public.orders(code,buyer_id,phone,address,delivery_address,pay_method,paid,status,delivery_fee,subtotal,total,idempotency_key)
 values(code,uid,p_phone,p_address,p_address,p_pay,false,'processing',fee,sub,total,p_key)
 returning id into oid;
 for ln in select value from jsonb_array_elements(lines) loop
  insert into public.order_items(order_id,vendor_id,product_id,name,price,qty,payout,status,pay_status,buyer_id)
  values(oid,(ln->>'vendor_id')::uuid,(ln->>'product_id')::uuid,ln->>'name',(ln->>'price')::numeric,
         (ln->>'qty')::integer,(ln->>'payout')::numeric,'processing',case when p_pay='transfer' then 'unpaid' else 'not_required' end,uid);
  update public.products set stock=stock-(ln->>'qty')::integer,updated_at=now() where id=(ln->>'product_id')::uuid;
 end loop;
 insert into public.order_events(order_code,status,note) values(code,'processing','Order placed');
 return jsonb_build_object('id',oid,'code',code,'total',total,'subtotal',sub,'delivery_fee',fee);
exception when unique_violation then
 if p_key is not null then
  select * into existing from public.orders where buyer_id=uid and idempotency_key=p_key;
  if found then return jsonb_build_object('id',existing.id,'code',existing.code,'total',existing.total,'subtotal',existing.subtotal,'delivery_fee',existing.delivery_fee); end if;
 end if;
 raise;
end $$;

create or replace function public.order_pay_info(p_code text)
returns jsonb language plpgsql stable security definer
set search_path = pg_catalog, public, auth
as $$
declare o public.orders%rowtype; vs jsonb;
begin
 select * into o from public.orders where code=p_code and buyer_id=auth.uid();
 if not found then raise exception 'Order not found'; end if;
 if o.pay_method<>'transfer' then raise exception 'This order is not a bank-transfer order'; end if;
 select coalesce(jsonb_agg(jsonb_build_object(
   'vendor_id',g.vendor_id,'business_name',g.business_name,'pay_status',g.pay_status,
   'items',g.items,'has_fee',g.rn=1,'amount',g.subtotal+case when g.rn=1 then o.delivery_fee else 0 end,
   'bank_name',g.bank_name,'account_number',g.account_number,'account_name',g.account_name,'phone',g.phone
 ) order by g.rn),'[]'::jsonb)
 into vs
 from (
  select oi.vendor_id,max(v.business_name) business_name,
   case when bool_and(oi.pay_status='confirmed') then 'confirmed'
        when bool_or(oi.pay_status='rejected') then 'rejected'
        when bool_or(oi.pay_status='submitted') then 'submitted' else 'unpaid' end pay_status,
   jsonb_agg(jsonb_build_object('qty',oi.qty,'name',oi.name,'price',oi.price) order by oi.created_at) items,
   sum(oi.price*oi.qty) subtotal,
   max(v.bank_name) bank_name,max(v.account_number) account_number,max(v.account_name) account_name,max(v.phone) phone,
   row_number() over(order by min(oi.created_at),oi.vendor_id) rn
  from public.order_items oi join public.vendors v on v.user_id=oi.vendor_id
  where oi.order_id=o.id group by oi.vendor_id
 ) g;
 return jsonb_build_object('code',o.code,'total',o.total,'delivery_fee',o.delivery_fee,'vendors',vs);
end $$;

create or replace function public.submit_transfer(p_code text,p_vendor uuid)
returns void language plpgsql security definer
set search_path = pg_catalog, public, auth
as $$
declare o public.orders%rowtype; receipt_path text;
begin
 select * into o from public.orders where code=p_code and buyer_id=auth.uid() for update;
 if not found then raise exception 'Order not found'; end if;
 if o.pay_method<>'transfer' or o.paid or o.status='cancelled' then raise exception 'Payment cannot be submitted for this order'; end if;
 if not exists(select 1 from public.order_items where order_id=o.id and vendor_id=p_vendor) then raise exception 'Vendor is not part of this order'; end if;
 select m.image_path into receipt_path
 from public.messages m join public.conversations c on c.id=m.conversation_id
 where m.order_code=p_code and m.sender_id=auth.uid() and c.buyer_id=auth.uid() and c.vendor_id=p_vendor and m.image_path is not null
 order by m.created_at desc limit 1;
 update public.order_items set pay_status='submitted',payment_receipt=coalesce(receipt_path,payment_receipt)
 where order_id=o.id and vendor_id=p_vendor and pay_status in ('unpaid','rejected','submitted');
 insert into public.order_events(order_code,status,note) values(p_code,'payment_submitted','Buyer submitted bank transfer confirmation');
end $$;

create or replace function public.vendor_confirm_payment(p_code text)
returns void language plpgsql security definer
set search_path = pg_catalog, public, auth
as $$
declare o public.orders%rowtype;
begin
 select * into o from public.orders where code=p_code for update;
 if not found then raise exception 'Order not found'; end if;
 if not exists(select 1 from public.order_items where order_id=o.id and vendor_id=auth.uid()) then raise exception 'Vendor access denied'; end if;
 if o.pay_method<>'transfer' or o.status='cancelled' then raise exception 'This payment cannot be confirmed'; end if;
 if not exists(select 1 from public.order_items where order_id=o.id and vendor_id=auth.uid() and pay_status='submitted') then
  raise exception 'The buyer has not submitted payment confirmation yet';
 end if;
 update public.order_items set pay_status='confirmed' where order_id=o.id and vendor_id=auth.uid();
 if not exists(select 1 from public.order_items where order_id=o.id and pay_status<>'confirmed') then
  update public.orders set paid=true,updated_at=now() where id=o.id;
  insert into public.order_events(order_code,status,note) values(p_code,'paid','All vendors confirmed bank transfer');
 end if;
end $$;

create or replace function kampza_private.refund_order_item(p_item uuid,p_reason text)
returns numeric language plpgsql security definer
set search_path = pg_catalog, public, auth, kampza_private
as $$
declare it public.order_items%rowtype; o public.orders%rowtype; amount numeric(14,2); delivery numeric(14,2):=0; ref text;
begin
 select * into it from public.order_items where id=p_item for update;
 if not found then raise exception 'Order item not found'; end if;
 select * into o from public.orders where id=it.order_id for update;
 if not found or not o.paid then return 0; end if;
 ref:='refund:item:'||it.id::text;
 if exists(select 1 from public.wallet_tx where reference=ref) then return 0; end if;
 amount:=round(it.price*it.qty,2);
 if not exists(select 1 from public.order_items where order_id=o.id and id<>it.id and status<>'cancelled') then
  delivery:=greatest(0,o.delivery_fee);
  if exists(select 1 from public.wallet_tx where reference='refund:delivery:'||o.id::text) then delivery:=0; end if;
 end if;
 amount:=amount+delivery;
 insert into public.wallets(user_id,balance) values(o.buyer_id,amount)
 on conflict(user_id) do update set balance=public.wallets.balance+excluded.balance,updated_at=now();
 insert into public.wallet_tx(user_id,amount,type,title,note,reference)
 values(o.buyer_id,amount,'refund','Order refund',left(coalesce(p_reason,'Order item cancelled'),180),ref);
 if delivery>0 then
  insert into public.wallet_tx(user_id,amount,type,title,note,reference)
  values(o.buyer_id,delivery,'refund','Delivery fee refund','Delivery fee refunded because all order items were cancelled','refund:delivery:'||o.id::text)
  on conflict do nothing;
 end if;
 update public.orders set refunded_total=refunded_total+amount,updated_at=now() where id=o.id;
 return amount;
end $$;
revoke all on function kampza_private.refund_order_item(uuid,text) from public,anon,authenticated;

create or replace function public.vendor_set_item(p_item uuid,p_status text)
returns void language plpgsql security definer
set search_path = pg_catalog, public, auth, kampza_private
as $$
declare it public.order_items%rowtype; o public.orders%rowtype; allowed boolean:=false;
begin
 select * into it from public.order_items where id=p_item and vendor_id=auth.uid() for update;
 if not found then raise exception 'Order item not found'; end if;
 select * into o from public.orders where id=it.order_id for update;
 if p_status not in ('packed','shipped','delivered','cancelled') then raise exception 'Invalid item status'; end if;
 if it.status=p_status then return; end if;
 if p_status='packed' then allowed:=it.status in ('pending','processing') and (o.pay_method<>'transfer' or it.pay_status='confirmed');
 elsif p_status='shipped' then allowed:=it.status='packed';
 elsif p_status='delivered' then allowed:=it.status='shipped';
 elsif p_status='cancelled' then allowed:=it.status in ('pending','processing','packed','shipped'); end if;
 if not allowed then raise exception 'Invalid order status transition'; end if;
 update public.order_items set status=p_status where id=p_item;
 if p_status='cancelled' then
  if it.product_id is not null then update public.products set stock=stock+it.qty,updated_at=now() where id=it.product_id; end if;
  perform kampza_private.refund_order_item(p_item,'Vendor cancelled or rejected an order item');
 end if;
 if not exists(select 1 from public.order_items where order_id=o.id and status<>'delivered') then
  update public.orders set status='completed',updated_at=now() where id=o.id;
 elsif not exists(select 1 from public.order_items where order_id=o.id and status<>'cancelled') then
  update public.orders set status='cancelled',updated_at=now() where id=o.id;
 else
  update public.orders set status='processing',updated_at=now() where id=o.id;
 end if;
 insert into public.order_events(order_code,status,note) values(o.code,p_status,'Vendor updated an order item');
end $$;

create or replace function public.cancel_order(p_code text)
returns jsonb language plpgsql security definer
set search_path = pg_catalog, public, auth, kampza_private
as $$
declare o public.orders%rowtype; it public.order_items%rowtype; refunded numeric(14,2):=0; one_refund numeric(14,2);
begin
 select * into o from public.orders where code=p_code and buyer_id=auth.uid() for update;
 if not found then raise exception 'Order not found'; end if;
 if o.status in ('cancelled','completed') then raise exception 'This order can no longer be cancelled'; end if;
 if not exists(select 1 from public.order_items where order_id=o.id and status in ('pending','processing'))
   or exists(select 1 from public.order_items where order_id=o.id and status not in ('pending','processing','cancelled')) then
  raise exception 'This order can no longer be cancelled';
 end if;
 for it in select * from public.order_items where order_id=o.id and status<>'cancelled' for update loop
  update public.order_items set status='cancelled' where id=it.id;
  if it.product_id is not null then update public.products set stock=stock+it.qty,updated_at=now() where id=it.product_id; end if;
  one_refund:=kampza_private.refund_order_item(it.id,'Customer cancelled order');
  refunded:=refunded+coalesce(one_refund,0);
 end loop;
 update public.orders set status='cancelled',refunded_total=refunded_total+0,updated_at=now() where id=o.id;
 insert into public.order_events(order_code,status,note) values(p_code,'cancelled','Buyer cancelled the order');
 return jsonb_build_object('cancelled',true,'refund',refunded);
end $$;

create or replace function public.vendor_balance()
returns jsonb language plpgsql stable security definer
set search_path = pg_catalog, public, auth
as $$
declare earned numeric(14,2); pending numeric(14,2); paid numeric(14,2);
begin
 if not exists(select 1 from public.vendors where user_id=auth.uid() and status='approved') then raise exception 'Approved vendor account required'; end if;
 select coalesce(sum(payout),0) into earned from public.order_items where vendor_id=auth.uid() and status='delivered';
 select coalesce(sum(amount),0) into pending from public.payouts where vendor_id=auth.uid() and status='pending';
 select coalesce(sum(amount),0) into paid from public.payouts where vendor_id=auth.uid() and status='paid';
 return jsonb_build_object('earned',earned,'pending',pending,'paid',paid,'available',greatest(0,earned-pending-paid));
end $$;

create or replace function public.request_payout(p_amount numeric)
returns uuid language plpgsql security definer
set search_path = pg_catalog, public, auth
as $$
declare v public.vendors%rowtype; bal jsonb; payout_id uuid;
begin
 select * into v from public.vendors where user_id=auth.uid() and status='approved' for update;
 if not found then raise exception 'Approved vendor account required'; end if;
 if v.bank_name is null or v.account_number is null or v.account_name is null then raise exception 'Complete and verify your payout bank details first'; end if;
 if p_amount is null or p_amount<1000 or p_amount<>trunc(p_amount) then raise exception 'Minimum payout is ₦1,000 and amount must be a whole naira value'; end if;
 bal:=public.vendor_balance();
 if p_amount>(bal->>'available')::numeric then raise exception 'Insufficient available vendor balance'; end if;
 insert into public.payouts(vendor_id,amount,status,note) values(auth.uid(),p_amount,'pending','Vendor payout request') returning id into payout_id;
 return payout_id;
end $$;

create or replace function public.approve_vendor(p_user uuid,p_status text)
returns void language plpgsql security definer
set search_path = pg_catalog, public, auth, kampza_private
as $$
declare r text;
begin
 r:=kampza_private.current_admin_role();
 if r not in ('owner','manager') then raise exception 'Owner or manager role required'; end if;
 if p_status not in ('approved','pending','suspended','rejected') then raise exception 'Invalid vendor status'; end if;
 update public.vendors set status=p_status,updated_at=now() where user_id=p_user;
 if not found then raise exception 'Vendor not found'; end if;
 insert into public.admin_audit_log(actor_role,actor_id,action,target_table,target_id,details)
 values(r,auth.uid(),'vendor_status_changed','vendors',p_user::text,jsonb_build_object('status',p_status));
end $$;

create or replace function public.admin_adjust_wallet(p_user uuid,p_amount numeric,p_note text)
returns numeric language plpgsql security definer
set search_path = pg_catalog, public, auth, kampza_private
as $$
declare r text; new_balance numeric(14,2); ref text;
begin
 r:=kampza_private.current_admin_role();
 if r not in ('owner','finance') then raise exception 'Owner or finance role required'; end if;
 if p_user is null or p_amount is null or p_amount=0 or abs(p_amount)>100000000 then raise exception 'Invalid adjustment amount'; end if;
 if length(trim(coalesce(p_note,'')))<3 then raise exception 'A reason is required'; end if;
 insert into public.wallets(user_id,balance) values(p_user,0) on conflict(user_id) do nothing;
 select balance into new_balance from public.wallets where user_id=p_user for update;
 if new_balance+p_amount<0 then raise exception 'Wallet balance cannot become negative'; end if;
 update public.wallets set balance=balance+p_amount,updated_at=now() where user_id=p_user returning balance into new_balance;
 ref:='admin-adjust:'||gen_random_uuid()::text;
 insert into public.wallet_tx(user_id,amount,type,title,note,reference)
 values(p_user,p_amount,'admin_adjustment','Admin wallet adjustment',left(trim(p_note),180),ref);
 insert into public.admin_audit_log(actor_role,actor_id,action,target_table,target_id,details)
 values(r,auth.uid(),'wallet_adjusted','wallets',p_user::text,jsonb_build_object('amount',p_amount,'note',left(trim(p_note),180)));
 return new_balance;
end $$;

create or replace function public.mark_payout_paid(p_id uuid,p_ref text)
returns void language plpgsql security definer
set search_path = pg_catalog, public, auth, kampza_private
as $$
declare r text;
begin
 r:=kampza_private.current_admin_role();
 if r not in ('owner','finance') then raise exception 'Owner or finance role required'; end if;
 if length(trim(coalesce(p_ref,'')))<3 then raise exception 'A valid transfer reference is required'; end if;
 update public.payouts set status='paid',reference=left(trim(p_ref),160),paid_at=now()
 where id=p_id and status='pending';
 if not found then raise exception 'Pending payout not found or already processed'; end if;
 insert into public.admin_audit_log(actor_role,actor_id,action,target_table,target_id,details)
 values(r,auth.uid(),'payout_paid','payouts',p_id::text,jsonb_build_object('reference',left(trim(p_ref),160)));
end $$;

create or replace function public.admin_clear_orders(p_confirm text,p_force boolean default false)
returns integer language plpgsql security definer
set search_path = pg_catalog, public, auth, kampza_private
as $$
declare r text; n integer;
begin
 r:=kampza_private.current_admin_role();
 if r is distinct from 'owner' then raise exception 'Owner role required'; end if;
 if p_confirm<>'CLEAR ORDERS' then raise exception 'Confirmation text did not match'; end if;
 if exists(select 1 from public.orders where paid=true and status not in ('cancelled','completed')) and not coalesce(p_force,false) then
  raise exception 'Paid open orders must be refunded or explicitly reviewed before deletion';
 end if;
 delete from public.order_events;
 delete from public.order_items;
 delete from public.orders;
 get diagnostics n = row_count;
 insert into public.admin_audit_log(actor_role,actor_id,action,target_table,target_id,details)
 values(r,auth.uid(),'orders_cleared','orders','all',jsonb_build_object('count',n,'force',coalesce(p_force,false)));
 return n;
end $$;

create or replace function public.set_order_location(p_code text,p_lat double precision,p_lng double precision,p_acc double precision,p_src text)
returns void language plpgsql security definer
set search_path = pg_catalog, public, auth
as $$
begin
 update public.orders set location_lat=p_lat,location_lng=p_lng,location_accuracy=p_acc,
   location_source=case when p_src in ('gps','manual') then p_src else 'manual' end,updated_at=now()
 where code=p_code and buyer_id=auth.uid();
 if not found then raise exception 'Order not found'; end if;
end $$;

create or replace function public.daily_open(p_name text default '')
returns jsonb language plpgsql security definer
set search_path = pg_catalog, public, auth, kampza_private
as $$
declare uid uuid:=auth.uid(); today_lagos date; first_open boolean; campaign record; nm text; inserted_count integer;
begin
 if uid is null then raise exception 'Authentication required'; end if;
 today_lagos:=(now() at time zone 'Africa/Lagos')::date;
 insert into kampza_private.daily_open_users(user_id) values(uid) on conflict(user_id) do nothing;
 get diagnostics inserted_count = row_count;
 first_open:=inserted_count=1;
 insert into kampza_private.daily_open_log(user_id,open_date) values(uid,today_lagos) on conflict do nothing;
 get diagnostics inserted_count = row_count;
 if inserted_count=0 then return jsonb_build_object('show',false); end if;
 nm:=left(trim(coalesce(p_name,'')),60);
 select * into campaign from kampza_private.seasonal_campaigns
 where active=true and starts_at<=now() and ends_at>now()
 order by starts_at desc limit 1;
 if found then
  return jsonb_build_object('show',true,'title',campaign.title,'body',campaign.body,'kind','seasonal');
 elsif first_open then
  return jsonb_build_object('show',true,'title',case when nm<>'' then 'Welcome to KAMPZA, '||nm||'!' else 'Welcome to KAMPZA!' end,
    'body','Your KAMPZA account is ready. Discover products, connect with vendors and enjoy a smoother shopping experience.','kind','first');
 else
  return jsonb_build_object('show',true,'title','Welcome back to KAMPZA 👋',
    'body','A fresh day to discover something you love. Explore the store and see what is new.','kind','daily');
 end if;
end $$;

create or replace function public.delete_my_account()
returns jsonb language plpgsql security definer
set search_path = pg_catalog, public, auth, kampza_private
as $$
declare uid uuid:=auth.uid(); em text; rid uuid;
begin
 if uid is null then raise exception 'Authentication required'; end if;
 select email into em from auth.users where id=uid;
 insert into kampza_private.account_deletion_requests(user_id,email)
 values(uid,em) returning id into rid;
 return jsonb_build_object('requested',true,'request_id',rid,'auth_identity_retained',true,
   'message','Your account deletion request has been recorded. Sign-in identity removal is pending the separate authentication migration.');
end $$;

create or replace function public.wallet_credit_paystack(p_user uuid,p_amount numeric,p_reference text)
returns numeric language plpgsql security definer
set search_path = pg_catalog, public, auth
as $$
declare new_balance numeric(14,2);
begin
 if current_setting('request.jwt.claim.role',true) is distinct from 'service_role' then raise exception 'Service role required'; end if;
 if p_user is null or p_amount is null or p_amount<=0 or p_amount<>round(p_amount,2) or length(trim(coalesce(p_reference,'')))<6 then raise exception 'Invalid verified payment'; end if;
 if exists(select 1 from public.wallet_tx where reference=p_reference) then
  select balance into new_balance from public.wallets where user_id=p_user;
  return coalesce(new_balance,0);
 end if;
 insert into public.wallets(user_id,balance) values(p_user,p_amount)
 on conflict(user_id) do update set balance=public.wallets.balance+excluded.balance,updated_at=now()
 returning balance into new_balance;
 insert into public.wallet_tx(user_id,amount,type,title,note,reference)
 values(p_user,p_amount,'credit','Wallet funding','Verified Paystack wallet funding',p_reference);
 return new_balance;
end $$;

-- The role-gated RPCs are the only supported way to make privileged changes.
revoke all on function public.is_admin() from public,anon;
revoke all on function public.admin_role() from public,anon;
revoke all on function public.admin_list_staff() from public,anon;
revoke all on function public.admin_set_role(text,text,boolean) from public,anon;
revoke all on function public.admin_users() from public,anon;
revoke all on function public.log_admin(text,text,text,jsonb) from public,anon;
revoke all on function public.register_vendor() from public,anon;
revoke all on function public.place_order(jsonb,text,text,text,text) from public,anon;
revoke all on function public.order_pay_info(text) from public,anon;
revoke all on function public.submit_transfer(text,uuid) from public,anon;
revoke all on function public.vendor_confirm_payment(text) from public,anon;
revoke all on function public.vendor_set_item(uuid,text) from public,anon;
revoke all on function public.cancel_order(text) from public,anon;
revoke all on function public.vendor_balance() from public,anon;
revoke all on function public.request_payout(numeric) from public,anon;
revoke all on function public.approve_vendor(uuid,text) from public,anon;
revoke all on function public.admin_adjust_wallet(uuid,numeric,text) from public,anon;
revoke all on function public.mark_payout_paid(uuid,text) from public,anon;
revoke all on function public.admin_clear_orders(text,boolean) from public,anon;
revoke all on function public.set_order_location(text,double precision,double precision,double precision,text) from public,anon;
revoke all on function public.daily_open(text) from public,anon;
revoke all on function public.delete_my_account() from public,anon;
revoke all on function public.wallet_credit_paystack(uuid,numeric,text) from public,anon,authenticated;
grant execute on function public.is_admin(),public.admin_role(),public.admin_list_staff(),public.admin_set_role(text,text,boolean),
 public.admin_users(),public.log_admin(text,text,text,jsonb),public.register_vendor(),public.place_order(jsonb,text,text,text,text),
 public.order_pay_info(text),public.submit_transfer(text,uuid),public.vendor_confirm_payment(text),public.vendor_set_item(uuid,text),
 public.cancel_order(text),public.vendor_balance(),public.request_payout(numeric),public.approve_vendor(uuid,text),
 public.admin_adjust_wallet(uuid,numeric,text),public.mark_payout_paid(uuid,text),public.admin_clear_orders(text,boolean),
 public.set_order_location(text,double precision,double precision,double precision,text),public.daily_open(text),public.delete_my_account()
 to authenticated;
grant execute on function public.wallet_credit_paystack(uuid,numeric,text) to service_role;

-- Admin read access is role-checked in the database, not trusted to the browser.
drop policy if exists admin_read_orders on public.orders;
create policy admin_read_orders on public.orders for select to authenticated using (public.is_admin());
drop policy if exists admin_read_order_items on public.order_items;
create policy admin_read_order_items on public.order_items for select to authenticated using (public.is_admin());
drop policy if exists admin_read_vendors on public.vendors;
create policy admin_read_vendors on public.vendors for select to authenticated using (public.is_admin());
drop policy if exists admin_manage_products on public.products;
create policy admin_manage_products on public.products for all to authenticated using (public.is_admin()) with check (public.is_admin());
drop policy if exists admin_read_products on public.products;
create policy admin_read_products on public.products for select to authenticated using (public.is_admin());
drop policy if exists admin_read_wallets on public.wallets;
create policy admin_read_wallets on public.wallets for select to authenticated using (public.is_admin());
drop policy if exists admin_read_wallet_tx on public.wallet_tx;
create policy admin_read_wallet_tx on public.wallet_tx for select to authenticated using (public.is_admin());
drop policy if exists admin_read_payouts on public.payouts;
create policy admin_read_payouts on public.payouts for select to authenticated using (public.is_admin());
drop policy if exists admin_read_quotes on public.quotes;
create policy admin_read_quotes on public.quotes for select to authenticated using (public.is_admin());
drop policy if exists admin_update_quotes on public.quotes;
create policy admin_update_quotes on public.quotes for update to authenticated using (public.is_admin()) with check (public.is_admin());
drop policy if exists admin_read_audit on public.admin_audit_log;
create policy admin_read_audit on public.admin_audit_log for select to authenticated using (public.is_admin());
drop policy if exists admin_read_events on public.order_events;
create policy admin_read_events on public.order_events for select to authenticated using (public.is_admin());
drop policy if exists admin_update_settings on public.settings;
create policy admin_update_settings on public.settings for update to authenticated using (public.is_admin()) with check (public.is_admin());
drop policy if exists admin_manage_promotions on public.promotions;
create policy admin_manage_promotions on public.promotions for all to authenticated using (public.is_admin()) with check (public.is_admin());
drop policy if exists admin_read_reviews on public.reviews;
create policy admin_read_reviews on public.reviews for select to authenticated using (public.is_admin());
drop policy if exists admin_read_addresses on public.addresses;
create policy admin_read_addresses on public.addresses for select to authenticated using (public.is_admin());

