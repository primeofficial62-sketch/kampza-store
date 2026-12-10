
create or replace function public.admin_deletion_requests()
returns jsonb language plpgsql stable security definer
set search_path=pg_catalog,public,auth,kampza_private
as $$
declare r text; out_json jsonb;
begin
 r:=kampza_private.current_admin_role();
 if r is null or r not in ('owner','manager') then raise exception 'Owner or manager role required'; end if;
 select coalesce(jsonb_agg(jsonb_build_object('id',id,'user_id',user_id,'email',email,'status',status,'created_at',created_at) order by created_at desc),'[]'::jsonb)
 into out_json from kampza_private.account_deletion_requests where status in ('pending','processing');
 return out_json;
end $$;

create or replace function public.admin_set_deletion_request_status(p_id uuid,p_status text)
returns void language plpgsql security definer
set search_path=pg_catalog,public,auth,kampza_private
as $$
declare r text;
begin
 r:=kampza_private.current_admin_role();
 if r is distinct from 'owner' then raise exception 'Owner role required'; end if;
 if p_status not in ('processing','rejected') then raise exception 'Only processing or rejected can be set before authentication deletion is available'; end if;
 update kampza_private.account_deletion_requests set status=p_status where id=p_id and status in ('pending','processing');
 if not found then raise exception 'Deletion request not found'; end if;
 insert into public.admin_audit_log(actor_role,actor_id,action,target_table,target_id,details)
 values(r,auth.uid(),'account_deletion_request_updated','account_deletion_requests',p_id::text,jsonb_build_object('status',p_status));
end $$;
revoke all on function public.admin_deletion_requests() from public,anon;
revoke all on function public.admin_set_deletion_request_status(uuid,text) from public,anon;
grant execute on function public.admin_deletion_requests(),public.admin_set_deletion_request_status(uuid,text) to authenticated;
