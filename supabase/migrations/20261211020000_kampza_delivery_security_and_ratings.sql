drop policy if exists delivery_partner_update_self on public.delivery_partners;

create or replace function public.set_delivery_partner_online(p_online boolean)
returns boolean language plpgsql security definer set search_path=pg_catalog,public,auth as $$
begin
 if auth.uid() is null then raise exception 'Authentication required'; end if;
 if not coalesce(p_online,false) and exists(
  select 1 from public.delivery_assignments where rider_id=auth.uid() and status not in ('delivered','cancelled','failed')
 ) then raise exception 'Finish your active delivery before going offline'; end if;
 update public.delivery_partners set online=coalesce(p_online,false),last_seen_at=now(),updated_at=now()
 where user_id=auth.uid() and status='approved';
 if not found then raise exception 'Your Delivery Partner account is not approved'; end if;
 return p_online;
end $$;
revoke all on function public.set_delivery_partner_online(boolean) from public;
grant execute on function public.set_delivery_partner_online(boolean) to authenticated;

create or replace function public.submit_delivery_rating(p_assignment_id uuid,p_rating integer,p_comment text default null)
returns public.delivery_ratings language plpgsql security definer set search_path=pg_catalog,public,auth as $$
declare a public.delivery_assignments; r public.delivery_requests; v public.delivery_ratings;
begin
 if auth.uid() is null then raise exception 'Authentication required'; end if;
 if p_rating not between 1 and 5 then raise exception 'Choose a rating from 1 to 5'; end if;
 select * into a from public.delivery_assignments where id=p_assignment_id and status='delivered';
 if not found then raise exception 'Completed delivery not found'; end if;
 select * into r from public.delivery_requests where id=a.request_id and buyer_id=auth.uid();
 if not found then raise exception 'Only the customer can rate this delivery'; end if;
 insert into public.delivery_ratings(assignment_id,rider_id,buyer_id,rating,comment)
 values(a.id,a.rider_id,auth.uid(),p_rating,left(coalesce(p_comment,''),500))
 on conflict(assignment_id) do update set rating=excluded.rating,comment=excluded.comment
 returning * into v;
 update public.delivery_partners set rating=(select round(avg(rating)::numeric,2) from public.delivery_ratings where rider_id=a.rider_id),updated_at=now()
 where user_id=a.rider_id;
 return v;
end $$;
revoke all on function public.submit_delivery_rating(uuid,integer,text) from public;
grant execute on function public.submit_delivery_rating(uuid,integer,text) to authenticated;