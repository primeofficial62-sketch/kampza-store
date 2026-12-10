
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
 if not exists(select 1 from public.order_items where order_id=o.id and status not in ('delivered','cancelled')) then
  update public.orders set
   status=case when exists(select 1 from public.order_items where order_id=o.id and status='delivered') then 'completed' else 'cancelled' end,
   paid=case when o.pay_method='cod' and not exists(select 1 from public.order_items where order_id=o.id and status<>'delivered') then true else paid end,
   updated_at=now()
  where id=o.id;
 else
  update public.orders set status='processing',updated_at=now() where id=o.id;
 end if;
 insert into public.order_events(order_code,status,note) values(o.code,p_status,'Vendor updated an order item');
end $$;

create or replace function kampza_private.refund_order_item(p_item uuid,p_reason text)
returns numeric language plpgsql security definer
set search_path = pg_catalog, public, auth, kampza_private
as $$
declare it public.order_items%rowtype; o public.orders%rowtype; amount numeric(14,2); delivery numeric(14,2):=0; ref text; note_text text;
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
 end if;
 amount:=amount+delivery;
 insert into public.wallets(user_id,balance) values(o.buyer_id,amount)
 on conflict(user_id) do update set balance=public.wallets.balance+excluded.balance,updated_at=now();
 note_text:=left(coalesce(p_reason,'Order item cancelled')||case when delivery>0 then ' (includes delivery fee)' else '' end,180);
 insert into public.wallet_tx(user_id,amount,type,title,note,reference)
 values(o.buyer_id,amount,'refund','Order refund',note_text,ref);
 update public.orders set refunded_total=refunded_total+amount,updated_at=now() where id=o.id;
 return amount;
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
 if not exists(select 1 from public.order_items where order_id=o.id and vendor_id=p_vendor and status<>'cancelled') then
  raise exception 'Vendor is not part of this active order';
 end if;
 select m.image_path into receipt_path
 from public.messages m join public.conversations c on c.id=m.conversation_id
 where m.order_code=p_code and m.sender_id=auth.uid() and c.buyer_id=auth.uid() and c.vendor_id=p_vendor and m.image_path is not null
 order by m.created_at desc limit 1;
 update public.order_items set pay_status='submitted',payment_receipt=coalesce(receipt_path,payment_receipt)
 where order_id=o.id and vendor_id=p_vendor and status<>'cancelled' and pay_status in ('unpaid','rejected','submitted');
 if not found then raise exception 'No unpaid items remain for this vendor'; end if;
 insert into public.order_events(order_code,status,note) values(p_code,'payment_submitted','Buyer submitted bank transfer confirmation');
end $$;
