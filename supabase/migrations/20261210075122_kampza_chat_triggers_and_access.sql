
drop policy if exists conversations_participant_insert on public.conversations;
create policy conversations_participant_insert on public.conversations for insert to authenticated
with check (buyer_id=auth.uid() and vendor_id<>auth.uid()
 and exists(select 1 from public.vendors v where v.user_id=vendor_id and v.status='approved'));
drop policy if exists conversations_participant_update on public.conversations;
create policy conversations_participant_update on public.conversations for update to authenticated
using (buyer_id=auth.uid() or vendor_id=auth.uid())
with check (buyer_id=auth.uid() or vendor_id=auth.uid());

create or replace function public.kampza_message_after_insert()
returns trigger language plpgsql security definer set search_path=public as $$
begin
 update conversations set last_text=coalesce(nullif(new.body,''),'📷 Attachment'),
  last_message_at=new.created_at,
  buyer_unread=case when new.sender_id=buyer_id then buyer_unread else buyer_unread+1 end,
  vendor_unread=case when new.sender_id=vendor_id then vendor_unread else vendor_unread+1 end
 where id=new.conversation_id;
 return new;
end $$;
drop trigger if exists trg_kampza_message_after_insert on public.messages;
create trigger trg_kampza_message_after_insert after insert on public.messages
for each row execute function public.kampza_message_after_insert();

create or replace function public.kampza_touch_updated_at()
returns trigger language plpgsql as $$ begin new.updated_at=now(); return new; end $$;
drop trigger if exists trg_vendors_updated_at on public.vendors;
create trigger trg_vendors_updated_at before update on public.vendors
for each row execute function public.kampza_touch_updated_at();
drop trigger if exists trg_products_updated_at on public.products;
create trigger trg_products_updated_at before update on public.products
for each row execute function public.kampza_touch_updated_at();
drop trigger if exists trg_orders_updated_at on public.orders;
create trigger trg_orders_updated_at before update on public.orders
for each row execute function public.kampza_touch_updated_at();
