
create extension if not exists pgcrypto;

create table if not exists public.vendors (
 id uuid primary key default gen_random_uuid(),
 user_id uuid not null unique,
 status text not null default 'pending',
 business_name text, category text, location text, description text, phone text,
 bank_name text, account_number text, account_name text,
 created_at timestamptz not null default now(), updated_at timestamptz not null default now()
);

create table if not exists public.products (
 id uuid primary key default gen_random_uuid(),
 vendor_id uuid not null,
 name text not null, emoji text, price numeric(14,2) not null default 0,
 old_price numeric(14,2), category text, description text, brand text,
 specs jsonb not null default '{}'::jsonb, images jsonb not null default '[]'::jsonb,
 stock integer not null default 0, active boolean not null default false,
 created_at timestamptz not null default now(), updated_at timestamptz not null default now()
);

create table if not exists public.settings (
 id integer primary key default 1 check (id=1),
 delivery_fee numeric(14,2) not null default 0,
 commission_pct numeric(5,2) not null default 0,
 updated_at timestamptz not null default now()
);
insert into public.settings(id,delivery_fee,commission_pct) values(1,0,0) on conflict(id) do nothing;

create table if not exists public.product_ratings (
 product_id uuid primary key,
 avg numeric(4,2) not null default 0,
 n integer not null default 0,
 updated_at timestamptz not null default now()
);

create table if not exists public.orders (
 id uuid primary key default gen_random_uuid(),
 code text not null unique,
 buyer_id uuid not null,
 phone text, address text, delivery_address text,
 pay_method text, paid boolean not null default false,
 status text not null default 'pending',
 delivery_fee numeric(14,2) not null default 0,
 total numeric(14,2) not null default 0,
 created_at timestamptz not null default now(), updated_at timestamptz not null default now()
);

create table if not exists public.order_items (
 id uuid primary key default gen_random_uuid(),
 order_id uuid not null references public.orders(id) on delete cascade,
 vendor_id uuid not null,
 product_id uuid,
 name text not null, price numeric(14,2) not null default 0,
 qty integer not null default 1 check(qty>0),
 payout numeric(14,2) not null default 0,
 status text not null default 'pending',
 created_at timestamptz not null default now()
);

create table if not exists public.wallets (
 user_id uuid primary key,
 balance numeric(14,2) not null default 0 check(balance>=0),
 updated_at timestamptz not null default now()
);

create table if not exists public.wallet_tx (
 id uuid primary key default gen_random_uuid(),
 user_id uuid not null,
 amount numeric(14,2) not null,
 type text, note text, reference text,
 created_at timestamptz not null default now()
);

create table if not exists public.payouts (
 id uuid primary key default gen_random_uuid(),
 vendor_id uuid not null,
 amount numeric(14,2) not null check(amount>0),
 status text not null default 'pending',
 reference text, note text,
 created_at timestamptz not null default now(), paid_at timestamptz
);

create table if not exists public.addresses (
 id uuid primary key default gen_random_uuid(),
 user_id uuid not null,
 label text, campus text, hostel text, address text, phone text,
 is_default boolean not null default false,
 lat double precision, lng double precision, accuracy double precision, source text,
 created_at timestamptz not null default now()
);

create table if not exists public.quotes (
 id uuid primary key default gen_random_uuid(),
 user_id uuid not null,
 item text not null, qty integer not null default 1,
 budget numeric(14,2), note text,
 status text not null default 'Pending',
 reply_price numeric(14,2), reply_note text,
 created_at timestamptz not null default now(), updated_at timestamptz not null default now()
);

create table if not exists public.reviews (
 id uuid primary key default gen_random_uuid(),
 product_id uuid not null,
 user_id uuid not null,
 rating integer not null check(rating between 1 and 5),
 comment text, created_at timestamptz not null default now(),
 unique(product_id,user_id)
);

create table if not exists public.order_events (
 id uuid primary key default gen_random_uuid(),
 order_code text not null,
 status text not null,
 note text, created_at timestamptz not null default now()
);

create table if not exists public.conversations (
 id uuid primary key default gen_random_uuid(),
 buyer_id uuid not null, vendor_id uuid not null,
 last_text text, last_message_at timestamptz,
 vendor_unread integer not null default 0, buyer_unread integer not null default 0,
 created_at timestamptz not null default now(),
 unique(buyer_id,vendor_id)
);

create table if not exists public.messages (
 id uuid primary key default gen_random_uuid(),
 conversation_id uuid not null references public.conversations(id) on delete cascade,
 sender_id uuid not null, body text, image_path text, order_code text,
 created_at timestamptz not null default now()
);

create table if not exists public.promotions (
 id uuid primary key default gen_random_uuid(),
 product_id uuid not null,
 discount_type text not null,
 discount_value numeric(14,2) not null,
 ends_at timestamptz not null,
 headline text, active boolean not null default true,
 created_at timestamptz not null default now()
);

create table if not exists public.admin_audit_log (
 id uuid primary key default gen_random_uuid(),
 at timestamptz not null default now(),
 actor_role text, actor_id uuid, action text not null,
 target_table text, target_id text, details jsonb not null default '{}'::jsonb
);

create index if not exists products_active_created_idx on public.products(active,created_at desc);
create index if not exists products_vendor_created_idx on public.products(vendor_id,created_at desc);
create index if not exists orders_buyer_created_idx on public.orders(buyer_id,created_at desc);
create index if not exists order_items_order_idx on public.order_items(order_id);
create index if not exists order_items_vendor_idx on public.order_items(vendor_id,created_at desc);
create index if not exists wallet_tx_user_created_idx on public.wallet_tx(user_id,created_at desc);
create index if not exists payouts_vendor_created_idx on public.payouts(vendor_id,created_at desc);
create index if not exists addresses_user_created_idx on public.addresses(user_id,created_at desc);
create index if not exists quotes_user_created_idx on public.quotes(user_id,created_at desc);
create index if not exists reviews_product_created_idx on public.reviews(product_id,created_at desc);
create index if not exists order_events_code_created_idx on public.order_events(order_code,created_at);
create index if not exists conversations_buyer_idx on public.conversations(buyer_id,last_message_at desc);
create index if not exists conversations_vendor_idx on public.conversations(vendor_id,last_message_at desc);
create index if not exists messages_conversation_created_idx on public.messages(conversation_id,created_at);
create index if not exists promotions_active_ends_idx on public.promotions(active,ends_at);

alter table public.vendors enable row level security;
alter table public.products enable row level security;
alter table public.settings enable row level security;
alter table public.product_ratings enable row level security;
alter table public.orders enable row level security;
alter table public.order_items enable row level security;
alter table public.wallets enable row level security;
alter table public.wallet_tx enable row level security;
alter table public.payouts enable row level security;
alter table public.addresses enable row level security;
alter table public.quotes enable row level security;
alter table public.reviews enable row level security;
alter table public.order_events enable row level security;
alter table public.conversations enable row level security;
alter table public.messages enable row level security;
alter table public.promotions enable row level security;
alter table public.admin_audit_log enable row level security;

drop policy if exists products_public_active_read on public.products;
create policy products_public_active_read on public.products for select to anon, authenticated using (active = true or vendor_id = auth.uid());
drop policy if exists vendors_public_approved_read on public.vendors;
create policy vendors_public_approved_read on public.vendors for select to anon, authenticated using (status = 'approved' or user_id = auth.uid());
drop policy if exists vendors_owner_insert on public.vendors;
create policy vendors_owner_insert on public.vendors for insert to authenticated with check (user_id = auth.uid());
drop policy if exists vendors_owner_update on public.vendors;
create policy vendors_owner_update on public.vendors for update to authenticated using (user_id = auth.uid()) with check (user_id = auth.uid());

drop policy if exists settings_authenticated_read on public.settings;
create policy settings_authenticated_read on public.settings for select to anon, authenticated using (true);
drop policy if exists ratings_public_read on public.product_ratings;
create policy ratings_public_read on public.product_ratings for select to anon, authenticated using (true);
drop policy if exists reviews_public_read on public.reviews;
create policy reviews_public_read on public.reviews for select to anon, authenticated using (true);
drop policy if exists reviews_owner_write on public.reviews;
create policy reviews_owner_write on public.reviews for all to authenticated using (user_id=auth.uid()) with check (user_id=auth.uid());

drop policy if exists orders_buyer_read on public.orders;
create policy orders_buyer_read on public.orders for select to authenticated using (buyer_id=auth.uid());
drop policy if exists order_items_participant_read on public.order_items;
create policy order_items_participant_read on public.order_items for select to authenticated using (
 vendor_id=auth.uid() or exists(select 1 from public.orders o where o.id=order_id and o.buyer_id=auth.uid())
);
drop policy if exists wallet_owner_read on public.wallets;
create policy wallet_owner_read on public.wallets for select to authenticated using (user_id=auth.uid());
drop policy if exists wallet_tx_owner_read on public.wallet_tx;
create policy wallet_tx_owner_read on public.wallet_tx for select to authenticated using (user_id=auth.uid());
drop policy if exists payouts_vendor_read on public.payouts;
create policy payouts_vendor_read on public.payouts for select to authenticated using (vendor_id=auth.uid());
drop policy if exists addresses_owner_all on public.addresses;
create policy addresses_owner_all on public.addresses for all to authenticated using (user_id=auth.uid()) with check (user_id=auth.uid());
drop policy if exists quotes_owner_all on public.quotes;
create policy quotes_owner_all on public.quotes for all to authenticated using (user_id=auth.uid()) with check (user_id=auth.uid());
drop policy if exists order_events_buyer_read on public.order_events;
create policy order_events_buyer_read on public.order_events for select to authenticated using (
 exists(select 1 from public.orders o where o.code=order_code and o.buyer_id=auth.uid())
);
drop policy if exists conversations_participant_read on public.conversations;
create policy conversations_participant_read on public.conversations for select to authenticated using (buyer_id=auth.uid() or vendor_id=auth.uid());
drop policy if exists messages_participant_all on public.messages;
create policy messages_participant_all on public.messages for all to authenticated using (
 exists(select 1 from public.conversations c where c.id=conversation_id and (c.buyer_id=auth.uid() or c.vendor_id=auth.uid()))
) with check (
 sender_id=auth.uid() and exists(select 1 from public.conversations c where c.id=conversation_id and (c.buyer_id=auth.uid() or c.vendor_id=auth.uid()))
);
drop policy if exists promotions_public_active_read on public.promotions;
create policy promotions_public_active_read on public.promotions for select to anon, authenticated using (active=true and ends_at>now());
