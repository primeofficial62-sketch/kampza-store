
alter table public.order_items add column if not exists pay_status text not null default 'unsubmitted';
alter table public.order_items add column if not exists payment_receipt text;
alter table public.order_items add column if not exists buyer_id uuid;
alter table public.wallet_tx add column if not exists title text;
alter table public.wallet_tx add column if not exists reference text;
alter table public.orders add column if not exists delivery_address text;
alter table public.vendors add column if not exists business_name text;
alter table public.vendors add column if not exists category text;
alter table public.vendors add column if not exists location text;
alter table public.vendors add column if not exists description text;
alter table public.vendors add column if not exists phone text;
alter table public.vendors add column if not exists bank_name text;
alter table public.vendors add column if not exists account_number text;
alter table public.vendors add column if not exists account_name text;

create or replace function public.apply_vendor(
 p_business_name text,p_category text,p_location text,p_description text,p_phone text,
 p_bank_name text,p_account_number text,p_account_name text
) returns void language plpgsql security invoker set search_path=public as $$
begin
 if auth.uid() is null then raise exception 'Authentication required'; end if;
 insert into vendors(user_id,status,business_name,category,location,description,phone,bank_name,account_number,account_name)
 values(auth.uid(),'pending',p_business_name,p_category,p_location,p_description,p_phone,p_bank_name,p_account_number,p_account_name)
 on conflict(user_id) do update set
 status='pending',business_name=excluded.business_name,category=excluded.category,
 location=excluded.location,description=excluded.description,phone=excluded.phone,
 bank_name=excluded.bank_name,account_number=excluded.account_number,account_name=excluded.account_name,
 updated_at=now();
end $$;

create or replace function public.vendor_update_profile(
 p_business_name text,p_category text,p_location text,p_description text,p_phone text,
 p_bank_name text,p_account_number text,p_account_name text
) returns void language plpgsql security invoker set search_path=public as $$
begin
 update vendors set business_name=p_business_name,category=p_category,location=p_location,
 description=p_description,phone=p_phone,bank_name=p_bank_name,account_number=p_account_number,
 account_name=p_account_name,updated_at=now()
 where user_id=auth.uid() and status='approved';
 if not found then raise exception 'Approved vendor account not found'; end if;
end $$;

create or replace function public.approved_vendor_ids()
returns setof uuid language sql stable security invoker set search_path=public as $$
 select user_id from vendors where status='approved';
$$;

create or replace function public.active_promos()
returns jsonb language sql stable security invoker set search_path=public as $$
 select coalesce(jsonb_agg(jsonb_build_object(
  'id',p.id,'product_id',p.product_id,'discount_type',p.discount_type,
  'discount_value',p.discount_value,'ends_at',p.ends_at,'headline',p.headline
 )), '[]'::jsonb)
 from promotions p where p.active=true and p.ends_at>now();
$$;

create or replace function public.start_chat(p_vendor uuid)
returns uuid language plpgsql security invoker set search_path=public as $$
declare v_id uuid;
begin
 if auth.uid() is null then raise exception 'Authentication required'; end if;
 if p_vendor=auth.uid() then raise exception 'Cannot chat with yourself'; end if;
 if not exists(select 1 from vendors where user_id=p_vendor and status='approved') then
  raise exception 'Vendor is not available';
 end if;
 insert into conversations(buyer_id,vendor_id)
 values(auth.uid(),p_vendor)
 on conflict(buyer_id,vendor_id) do update set buyer_id=excluded.buyer_id
 returning id into v_id;
 return v_id;
end $$;

create or replace function public.mark_chat_read(p_conv uuid)
returns void language plpgsql security invoker set search_path=public as $$
begin
 update conversations set
  buyer_unread=case when buyer_id=auth.uid() then 0 else buyer_unread end,
  vendor_unread=case when vendor_id=auth.uid() then 0 else vendor_unread end
 where id=p_conv and (buyer_id=auth.uid() or vendor_id=auth.uid());
end $$;

create or replace function public.chat_list()
returns table(conv_id uuid,other_name text,last_text text,unread integer,as_vendor boolean)
language sql stable security invoker set search_path=public as $$
 select c.id,
  coalesce(nullif(u.raw_user_meta_data->>'full_name',''),nullif(u.raw_user_meta_data->>'name',''),nullif(u.email,''),'KAMPZA user'),
  c.last_text,
  case when c.buyer_id=auth.uid() then c.buyer_unread else c.vendor_unread end,
  c.vendor_id=auth.uid()
 from conversations c
 left join auth.users u on u.id=case when c.buyer_id=auth.uid() then c.vendor_id else c.buyer_id end
 where c.buyer_id=auth.uid() or c.vendor_id=auth.uid()
 order by c.last_message_at desc nulls last,c.created_at desc;
$$;

grant execute on function public.apply_vendor(text,text,text,text,text,text,text,text) to authenticated;
grant execute on function public.vendor_update_profile(text,text,text,text,text,text,text,text) to authenticated;
grant execute on function public.approved_vendor_ids() to anon,authenticated;
grant execute on function public.active_promos() to anon,authenticated;
grant execute on function public.start_chat(uuid) to authenticated;
grant execute on function public.mark_chat_read(uuid) to authenticated;
grant execute on function public.chat_list() to authenticated;
