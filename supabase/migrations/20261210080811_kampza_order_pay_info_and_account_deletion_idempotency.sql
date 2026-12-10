
create unique index if not exists kampza_one_open_deletion_request_per_user
on kampza_private.account_deletion_requests(user_id)
where status in ('pending','processing');

create or replace function public.delete_my_account()
returns jsonb language plpgsql security definer
set search_path = pg_catalog, public, auth, kampza_private
as $$
declare uid uuid:=auth.uid(); em text; rid uuid;
begin
 if uid is null then raise exception 'Authentication required'; end if;
 select email into em from auth.users where id=uid;
 insert into kampza_private.account_deletion_requests(user_id,email)
 values(uid,em)
 on conflict(user_id) where status in ('pending','processing')
 do update set email=excluded.email
 returning id into rid;
 return jsonb_build_object('requested',true,'request_id',rid,'auth_identity_retained',true,
   'message','Your account deletion request has been recorded. Sign-in identity removal is pending the separate authentication migration.');
end $$;

create or replace function public.order_pay_info(p_code text)
returns jsonb language plpgsql stable security definer
set search_path = pg_catalog, public, auth
as $$
declare o public.orders%rowtype; vs jsonb; due_total numeric(14,2);
begin
 select * into o from public.orders where code=p_code and buyer_id=auth.uid();
 if not found then raise exception 'Order not found'; end if;
 if o.pay_method<>'transfer' then raise exception 'This order is not a bank-transfer order'; end if;
 if o.paid or o.status='cancelled' then raise exception 'Payment is no longer required for this order'; end if;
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
 if jsonb_array_length(vs)=0 then raise exception 'No active vendor items remain for this order'; end if;
 return jsonb_build_object('code',o.code,'total',due_total,'delivery_fee',o.delivery_fee,'vendors',vs);
end $$;
