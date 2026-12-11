create extension if not exists pgcrypto with schema extensions;

alter table public.vendors
  add column if not exists wallet_setup_status text not null default 'setup_required',
  add column if not exists wallet_pin_set_at timestamptz,
  add column if not exists wallet_activated_at timestamptz;

alter table public.vendors
  drop constraint if exists vendors_wallet_setup_status_check;
alter table public.vendors
  add constraint vendors_wallet_setup_status_check
  check (wallet_setup_status in ('setup_required','pending_activation','active'));

update public.vendors
   set wallet_setup_status = 'setup_required',
       wallet_pin_set_at = null,
       wallet_activated_at = null
 where status = 'approved'
   and wallet_setup_status not in ('pending_activation','active');

create table if not exists public.vendor_wallet_security (
  user_id uuid primary key references auth.users(id) on delete cascade,
  pin_hash text not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

alter table public.vendor_wallet_security enable row level security;
revoke all on table public.vendor_wallet_security from anon, authenticated, public, service_role;

create or replace function public.vendor_wallet_set_pin(p_pin text, p_confirm_pin text)
returns text
language plpgsql
security definer
set search_path = pg_catalog, public, extensions
as $$
declare
  v_user uuid := auth.uid();
  v_status text;
begin
  if v_user is null then
    raise exception 'Please sign in again.';
  end if;

  if p_pin is null or p_confirm_pin is null
     or p_pin !~ '^[0-9]{4}$'
     or p_confirm_pin !~ '^[0-9]{4}$' then
    raise exception 'Your wallet PIN must contain exactly four digits.';
  end if;

  if p_pin <> p_confirm_pin then
    raise exception 'The PINs do not match. Please try again.';
  end if;

  select wallet_setup_status into v_status
    from public.vendors
   where user_id = v_user
     and status = 'approved'
   for update;

  if not found then
    raise exception 'Only approved vendors can set up a wallet.';
  end if;

  if v_status <> 'setup_required' then
    raise exception 'Wallet PIN setup has already been submitted or activated.';
  end if;

  insert into public.vendor_wallet_security(user_id, pin_hash)
  values (v_user, extensions.crypt(p_pin, extensions.gen_salt('bf', 12)))
  on conflict (user_id) do update
    set pin_hash = excluded.pin_hash,
        updated_at = now();

  update public.vendors
     set wallet_setup_status = 'pending_activation',
         wallet_pin_set_at = now(),
         updated_at = now()
   where user_id = v_user;

  return 'pending_activation';
end;
$$;

revoke all on function public.vendor_wallet_set_pin(text,text) from public, anon;
grant execute on function public.vendor_wallet_set_pin(text,text) to authenticated;
