drop policy if exists delivery_request_read_eligible on public.delivery_requests;
create policy delivery_request_read_eligible on public.delivery_requests for select to authenticated using (
 buyer_id=auth.uid()
 or vendor_id=auth.uid()
 or exists(select 1 from public.delivery_assignments a where a.request_id=id and a.rider_id=auth.uid())
 or exists(select 1 from public.delivery_partners p where p.user_id=auth.uid() and p.status='approved' and p.online=true and p.last_seen_at>now()-interval '3 minutes' and (delivery_requests.city is null or p.city=delivery_requests.city) and (delivery_requests.state is null or p.state=delivery_requests.state))
);
create or replace function public.accept_delivery_request(p_request_id uuid)
returns public.delivery_assignments language plpgsql security definer set search_path=pg_catalog,public,auth as $$
declare p public.delivery_partners; r public.delivery_requests; a public.delivery_assignments;
begin
 select * into p from public.delivery_partners where user_id=auth.uid() and status='approved' and online=true and last_seen_at>now()-interval '3 minutes' for update;
 if not found then raise exception 'Go online with an approved Delivery Partner account first'; end if;
 select * into r from public.delivery_requests where id=p_request_id and status='available' and (city is null or city=p.city) and (state is null or state=p.state) for update;
 if not found then raise exception 'This delivery is no longer available'; end if;
 insert into public.delivery_assignments(request_id,rider_id,status) values(r.id,auth.uid(),'accepted') returning * into a;
 update public.delivery_requests set status='assigned',updated_at=now() where id=r.id;
 insert into public.delivery_events(assignment_id,actor_id,event,note) values(a.id,auth.uid(),'accepted','Delivery accepted by rider');
 return a;
end $$;
revoke all on function public.accept_delivery_request(uuid) from public;
grant execute on function public.accept_delivery_request(uuid) to authenticated;