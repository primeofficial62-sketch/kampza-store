
revoke all on function public.apply_vendor(text,text,text,text,text,text,text,text) from public,anon;
revoke all on function public.vendor_update_profile(text,text,text,text,text,text,text,text) from public,anon;
grant execute on function public.apply_vendor(text,text,text,text,text,text,text,text) to authenticated;
grant execute on function public.vendor_update_profile(text,text,text,text,text,text,text,text) to authenticated;

drop policy if exists vendors_owner_insert on public.vendors;
drop policy if exists products_vendor_manage on public.products;
create policy products_vendor_manage on public.products
for all to authenticated
using (
 vendor_id=(select auth.uid())
 and exists(select 1 from public.vendors v where v.user_id=(select auth.uid()) and v.status='approved')
)
with check (
 vendor_id=(select auth.uid())
 and exists(select 1 from public.vendors v where v.user_id=(select auth.uid()) and v.status='approved')
);
