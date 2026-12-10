-- KAMPZA homepage merchandising, product variants and push subscriptions
alter table public.order_items add column if not exists variant jsonb not null default '{}'::jsonb;
create table if not exists public.push_subscriptions(
 id uuid primary key default gen_random_uuid(), user_id uuid not null references auth.users(id) on delete cascade,
 endpoint text not null, subscription jsonb not null, updated_at timestamptz not null default now(),
 unique(user_id,endpoint)
);
alter table public.push_subscriptions enable row level security;
drop policy if exists push_subscriptions_owner_all on public.push_subscriptions;
create policy push_subscriptions_owner_all on public.push_subscriptions for all to authenticated using(user_id=auth.uid()) with check(user_id=auth.uid());
grant select,insert,update,delete on public.push_subscriptions to authenticated;

create or replace function public.homepage_best_sellers()
returns jsonb language sql stable security definer set search_path=pg_catalog,public
as $$
 select coalesce(jsonb_agg(jsonb_build_object('product_id',r.product_id,'units',r.units) order by r.units desc),'[]'::jsonb)
 from (select oi.product_id,sum(oi.qty)::bigint units from public.order_items oi join public.orders o on o.id=oi.order_id join public.products p on p.id=oi.product_id and p.active=true where oi.product_id is not null and oi.status<>'cancelled' and o.status<>'cancelled' group by oi.product_id order by units desc limit 12) r
$$;
revoke all on function public.homepage_best_sellers() from public;
grant execute on function public.homepage_best_sellers() to anon,authenticated;

create or replace function public.place_order(p_items jsonb,p_pay text,p_phone text,p_address text,p_key text default null)
returns jsonb language plpgsql security definer set search_path=pg_catalog,public,auth
as $$
declare uid uuid:=auth.uid(); x jsonb; p public.products%rowtype; q integer; sub numeric(14,2):=0; fee numeric(14,2):=0; total numeric(14,2); comm_pct numeric(6,3):=0; code text; oid uuid; lines jsonb:='[]'::jsonb; ln jsonb; chosen jsonb; k text; val text; allowed jsonb; existing public.orders%rowtype;
begin
 if uid is null then raise exception 'AUTH'; end if;
 if jsonb_typeof(p_items)<>'array' or jsonb_array_length(p_items)=0 then raise exception 'EMPTY'; end if;
 if p_pay not in ('cod','transfer') then raise exception 'Invalid payment method'; end if;
 if length(coalesce(p_phone,''))<7 or length(coalesce(p_address,''))<5 then raise exception 'BAD_DETAILS'; end if;
 if p_key is not null then select * into existing from public.orders where buyer_id=uid and idempotency_key=p_key; if found then return jsonb_build_object('id',existing.id,'code',existing.code,'total',existing.total,'subtotal',existing.subtotal,'delivery_fee',existing.delivery_fee); end if; end if;
 select coalesce(delivery_fee,0),coalesce(commission_pct,0) into fee,comm_pct from public.settings where id=1;
 if comm_pct<0 or comm_pct>50 then raise exception 'Invalid marketplace commission'; end if;
 for x in select value from jsonb_array_elements(p_items) loop
  q:=coalesce(nullif(x->>'qty','')::integer,nullif(x->>'q','')::integer,0); if q<1 or q>100 then raise exception 'Invalid item quantity'; end if;
  select * into p from public.products where id=(x->>'id')::uuid and active=true for update;
  if not found then raise exception 'UNAVAILABLE'; end if; if p.vendor_id=uid then raise exception 'You cannot buy your own product'; end if; if p.stock<q then raise exception 'OUT_OF_STOCK: %',p.name; end if;
  chosen:=coalesce(x->'variant','{}'::jsonb); if jsonb_typeof(chosen)<>'object' then raise exception 'Invalid product options'; end if;
  allowed:=coalesce(p.specs->'__variants','{}'::jsonb);
  for k,val in select key,value from jsonb_each_text(chosen) loop if not (allowed?k) or not exists(select 1 from jsonb_array_elements_text(allowed->k) as opt(value) where opt.value=val) then raise exception 'Invalid option for %',p.name; end if; end loop;
  for k in select key from jsonb_each(allowed) loop if not (chosen?k) then raise exception 'Please choose % for %',k,p.name; end if; end loop;
  sub:=sub+(p.price*q); lines:=lines||jsonb_build_array(jsonb_build_object('product_id',p.id,'vendor_id',p.vendor_id,'name',p.name,'price',p.price,'qty',q,'variant',chosen,'payout',round((p.price*q)*(1-comm_pct/100),2)));
 end loop;
 if sub<=0 then raise exception 'Invalid order total'; end if; total:=sub+fee;
 code:='KZ'||to_char(now() at time zone 'Africa/Lagos','YYMMDD')||upper(substr(replace(gen_random_uuid()::text,'-',''),1,8));
 insert into public.orders(code,buyer_id,phone,address,delivery_address,pay_method,paid,status,delivery_fee,subtotal,total,idempotency_key) values(code,uid,p_phone,p_address,p_address,p_pay,false,'processing',fee,sub,total,p_key) returning id into oid;
 for ln in select value from jsonb_array_elements(lines) loop
  insert into public.order_items(order_id,vendor_id,product_id,name,price,qty,payout,status,pay_status,buyer_id,variant) values(oid,(ln->>'vendor_id')::uuid,(ln->>'product_id')::uuid,ln->>'name',(ln->>'price')::numeric,(ln->>'qty')::integer,(ln->>'payout')::numeric,'processing',case when p_pay='transfer' then 'unpaid' else 'not_required' end,uid,ln->'variant');
  update public.products set stock=stock-(ln->>'qty')::integer,updated_at=now() where id=(ln->>'product_id')::uuid;
 end loop;
 insert into public.order_events(order_code,status,note) values(code,'processing','Order placed');
 return jsonb_build_object('id',oid,'code',code,'total',total,'subtotal',sub,'delivery_fee',fee);
exception when unique_violation then if p_key is not null then select * into existing from public.orders where buyer_id=uid and idempotency_key=p_key; if found then return jsonb_build_object('id',existing.id,'code',existing.code,'total',existing.total,'subtotal',existing.subtotal,'delivery_fee',existing.delivery_fee); end if; end if; raise;
end $$;
