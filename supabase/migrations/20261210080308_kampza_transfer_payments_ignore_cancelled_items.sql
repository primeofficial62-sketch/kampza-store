
create or replace function public.order_pay_info(p_code text)
returns jsonb language plpgsql stable security definer
set search_path = pg_catalog, public, auth
as $$
declare o public.orders%rowtype; vs jsonb; due_total numeric(14,2);
begin
 select * into o from public.orders where code=p_code and buyer_id=auth.uid();
 if not found then raise exception 'Order not found'; end if;
 if o.pay_method<>'transfer' then raise exception 'This order is not a bank-transfer order'; end if;
 select coalesce(sum(price*qty),0)+o.delivery_fee into due_total
 from public.order_items where order_id=o.id and status<>'cancelled';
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
  where oi.order_id=o.id and oi.status<>'cancelled'
  group by oi.vendor_id
 ) g;
 return jsonb_build_object('code',o.code,'total',due_total,'delivery_fee',o.delivery_fee,'vendors',vs);
end $$;

create or replace function public.vendor_confirm_payment(p_code text)
returns void language plpgsql security definer
set search_path = pg_catalog, public, auth
as $$
declare o public.orders%rowtype;
begin
 select * into o from public.orders where code=p_code for update;
 if not found then raise exception 'Order not found'; end if;
 if not exists(select 1 from public.order_items where order_id=o.id and vendor_id=auth.uid() and status<>'cancelled') then raise exception 'Vendor access denied'; end if;
 if o.pay_method<>'transfer' or o.status='cancelled' then raise exception 'This payment cannot be confirmed'; end if;
 if not exists(select 1 from public.order_items where order_id=o.id and vendor_id=auth.uid() and status<>'cancelled' and pay_status='submitted') then
  raise exception 'The buyer has not submitted payment confirmation yet';
 end if;
 update public.order_items set pay_status='confirmed'
 where order_id=o.id and vendor_id=auth.uid() and status<>'cancelled';
 if not exists(select 1 from public.order_items where order_id=o.id and status<>'cancelled' and pay_status<>'confirmed')
   and exists(select 1 from public.order_items where order_id=o.id and status<>'cancelled') then
  update public.orders set paid=true,updated_at=now() where id=o.id;
  insert into public.order_events(order_code,status,note) values(p_code,'paid','All active vendors confirmed bank transfer');
 end if;
end $$;
