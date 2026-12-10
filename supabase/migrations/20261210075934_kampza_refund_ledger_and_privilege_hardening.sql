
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
  if exists(select 1 from public.wallet_tx where reference='refund:delivery:'||o.id::text) then delivery:=0; end if;
 end if;
 amount:=amount+delivery;
 insert into public.wallets(user_id,balance) values(o.buyer_id,amount)
 on conflict(user_id) do update set balance=public.wallets.balance+excluded.balance,updated_at=now();
 note_text:=left(coalesce(p_reason,'Order item cancelled')||case when delivery>0 then ' (includes delivery fee)' else '' end,180);
 insert into public.wallet_tx(user_id,amount,type,title,note,reference)
 values(o.buyer_id,amount,'refund','Order refund',note_text,ref);
 if delivery>0 then
  insert into public.wallet_tx(user_id,amount,type,title,note,reference)
  values(o.buyer_id,0,'refund','Delivery fee refund','Included in the final item refund','refund:delivery:'||o.id::text)
  on conflict do nothing;
 end if;
 update public.orders set refunded_total=refunded_total+amount,updated_at=now() where id=o.id;
 return amount;
end $$;

create or replace function public.wallet_credit_paystack(p_user uuid,p_amount numeric,p_reference text)
returns numeric language plpgsql security definer
set search_path = pg_catalog, public, auth
as $$
declare new_balance numeric(14,2); old_tx public.wallet_tx%rowtype;
begin
 if current_setting('request.jwt.claim.role',true) is distinct from 'service_role' then raise exception 'Service role required'; end if;
 if p_user is null or p_amount is null or p_amount<=0 or p_amount<>round(p_amount,2) or length(trim(coalesce(p_reference,'')))<6 then raise exception 'Invalid verified payment'; end if;
 select * into old_tx from public.wallet_tx where reference=p_reference for update;
 if found then
  if old_tx.user_id<>p_user or old_tx.amount<>p_amount or old_tx.type<>'credit' then raise exception 'Payment reference conflict'; end if;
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

revoke all on function public.kampza_message_after_insert() from public,anon,authenticated;
revoke all on function public.rls_auto_enable() from public,anon,authenticated;
