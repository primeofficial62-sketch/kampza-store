
create or replace function public.admin_clear_orders(p_confirm text,p_force boolean default false)
returns integer language plpgsql security definer
set search_path = pg_catalog, public, auth, kampza_private
as $$
declare r text; n integer; o public.orders%rowtype; refund_amount numeric(14,2); ref text;
begin
 r:=kampza_private.current_admin_role();
 if r is distinct from 'owner' then raise exception 'Owner role required'; end if;
 if p_confirm<>'CLEAR ORDERS' then raise exception 'Confirmation text did not match'; end if;
 if exists(select 1 from public.orders where paid=true and status not in ('cancelled','completed')) and not coalesce(p_force,false) then
  raise exception 'Paid open orders must be refunded or explicitly reviewed before deletion';
 end if;
 if coalesce(p_force,false) then
  for o in select * from public.orders where paid=true and status not in ('cancelled','completed') for update loop
   refund_amount:=greatest(0,round(o.total-coalesce(o.refunded_total,0),2));
   ref:='admin-clear-refund:'||o.id::text;
   if refund_amount>0 and not exists(select 1 from public.wallet_tx where reference=ref) then
    insert into public.wallets(user_id,balance) values(o.buyer_id,refund_amount)
    on conflict(user_id) do update set balance=public.wallets.balance+excluded.balance,updated_at=now();
    insert into public.wallet_tx(user_id,amount,type,title,note,reference)
    values(o.buyer_id,refund_amount,'refund','Order refund','Refund issued to KAMPZA wallet before admin order cleanup: '||o.code,ref);
   end if;
  end loop;
 end if;
 delete from public.order_events;
 delete from public.order_items;
 delete from public.orders;
 get diagnostics n = row_count;
 insert into public.admin_audit_log(actor_role,actor_id,action,target_table,target_id,details)
 values(r,auth.uid(),'orders_cleared','orders','all',jsonb_build_object('count',n,'force',coalesce(p_force,false),'paid_open_refunded_to_wallet',coalesce(p_force,false)));
 return n;
end $$;
