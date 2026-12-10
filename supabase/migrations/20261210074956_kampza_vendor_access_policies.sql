
drop policy if exists products_vendor_manage on public.products;
create policy products_vendor_manage on public.products for all to authenticated using (vendor_id=auth.uid()) with check (vendor_id=auth.uid());
drop policy if exists order_items_vendor_read on public.order_items;
create policy order_items_vendor_read on public.order_items for select to authenticated using (vendor_id=auth.uid());
drop policy if exists payouts_vendor_read on public.payouts;
create policy payouts_vendor_read on public.payouts for select to authenticated using (vendor_id=auth.uid());
drop policy if exists admin_audit_no_public_access on public.admin_audit_log;
