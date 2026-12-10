create or replace function public.set_order_delivery_tip(p_code text,p_tip numeric)
returns public.orders language plpgsql security definer set search_path=pg_catalog,public,auth as $$
declare o public.orders;
begin
 if auth.uid() is null then raise exception 'Authentication required'; end if;
 if p_tip is null or p_tip<0 or p_tip>50000 then raise exception 'Enter a valid tip amount'; end if;
 select * into o from public.orders where code=p_code and buyer_id=auth.uid() for update;
 if not found then raise exception 'Order not found'; end if;
 if o.paid or o.status not in ('pending','processing') then raise exception 'The tip can no longer be changed for this order'; end if;
 update public.orders set total=greatest(0,total-coalesce(delivery_tip,0))+p_tip,delivery_tip=p_tip,updated_at=now()
 where id=o.id returning * into o;
 return o;
end $$;
revoke all on function public.set_order_delivery_tip(text,numeric) from public;
grant execute on function public.set_order_delivery_tip(text,numeric) to authenticated;