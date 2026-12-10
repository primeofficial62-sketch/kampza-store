create or replace function public.update_delivery_status(p_assignment_id uuid,p_status text)
returns public.delivery_assignments language plpgsql security definer set search_path=pg_catalog,public,auth as $$
declare a public.delivery_assignments; r public.delivery_requests; o public.orders; remaining integer;
begin
 if p_status not in ('at_pickup','picked_up','on_the_way','arrived','delivered','failed') then raise exception 'Invalid delivery status'; end if;
 select * into a from public.delivery_assignments where id=p_assignment_id and rider_id=auth.uid() for update;
 if not found then raise exception 'Delivery not found'; end if;
 if a.status in ('delivered','cancelled','failed') then raise exception 'This delivery is already closed'; end if;
 if p_status='picked_up' and a.status not in ('accepted','at_pickup') then raise exception 'Confirm pickup after arriving at the vendor'; end if;
 if p_status='on_the_way' and a.status not in ('picked_up','on_the_way') then raise exception 'Confirm collection first'; end if;
 if p_status='delivered' and a.status not in ('arrived','on_the_way') then raise exception 'Confirm arrival before completing delivery'; end if;
 select * into r from public.delivery_requests where id=a.request_id for update;
 select * into o from public.orders where id=r.order_id;
 update public.delivery_assignments set status=p_status,updated_at=now(),
  picked_up_at=case when p_status='picked_up' then now() else picked_up_at end,
  delivered_at=case when p_status='delivered' then now() else delivered_at end
 where id=a.id returning * into a;
 update public.delivery_requests set status=p_status,updated_at=now() where id=a.request_id;
 insert into public.delivery_events(assignment_id,actor_id,event,note) values(a.id,auth.uid(),p_status,null);
 if p_status='picked_up' then
  update public.order_items set status='shipped' where order_id=r.order_id and vendor_id=r.vendor_id and status in ('packed','processing');
  insert into public.order_events(order_code,status,note) values(o.code,'shipped','Delivery Partner collected the order from the vendor.');
 end if;
 if p_status='delivered' then
  update public.order_items set status='delivered' where order_id=r.order_id and vendor_id=r.vendor_id and status in ('shipped','packed','processing');
  select count(*) into remaining from public.order_items where order_id=r.order_id and status<>'delivered' and status<>'cancelled';
  if remaining=0 then
   update public.orders set status='delivered',updated_at=now() where id=r.order_id;
   insert into public.order_events(order_code,status,note) values(o.code,'delivered','All order deliveries have been completed.');
  end if;
  update public.delivery_partners set completed_trips=completed_trips+1,updated_at=now() where user_id=auth.uid();
 end if;
 return a;
end $$;
revoke all on function public.update_delivery_status(uuid,text) from public;
grant execute on function public.update_delivery_status(uuid,text) to authenticated;