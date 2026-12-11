alter table public.delivery_partners
  add column if not exists wallet_setup_status text not null default 'setup_required',
  add column if not exists wallet_pin_set_at timestamptz,
  add column if not exists wallet_activated_at timestamptz;

alter table public.delivery_partners
  drop constraint if exists delivery_partners_wallet_setup_status_check;
alter table public.delivery_partners
  add constraint delivery_partners_wallet_setup_status_check
  check (wallet_setup_status in ('setup_required','pending_activation','active','rejected'));

create table if not exists public.delivery_partner_wallet_security (
  user_id uuid primary key references auth.users(id) on delete cascade,
  pin_hash text not null,
  failed_attempts integer not null default 0,
  locked_until timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
alter table public.delivery_partner_wallet_security enable row level security;
revoke all on public.delivery_partner_wallet_security from anon, authenticated;

create or replace function public.delivery_partner_wallet_set_pin(p_pin text, p_confirm_pin text)
returns text
language plpgsql
security definer
set search_path = pg_catalog, public, auth, extensions
as $$
declare v_user uuid := auth.uid(); v_status text;
begin
  if v_user is null then raise exception 'Please sign in again.'; end if;
  if p_pin is null or p_confirm_pin is null or p_pin !~ '^[0-9]{4}$' or p_confirm_pin !~ '^[0-9]{4}$'
    then raise exception 'Your wallet PIN must contain exactly four digits.'; end if;
  if p_pin <> p_confirm_pin then raise exception 'The PINs do not match.'; end if;
  if p_pin in ('0000','1111','1234','2222','3333','4444','5555','6666','7777','8888','9999')
    then raise exception 'Choose a less predictable four-digit PIN.'; end if;
  select wallet_setup_status into v_status
    from public.delivery_partners where user_id=v_user and status in ('pending','approved')
    for update;
  if not found then raise exception 'Complete your delivery partner application first.'; end if;
  if v_status in ('pending_activation','active') then raise exception 'Wallet PIN setup has already been completed.'; end if;
  insert into public.delivery_partner_wallet_security(user_id,pin_hash)
  values(v_user,extensions.crypt(p_pin,extensions.gen_salt('bf',12)))
  on conflict(user_id) do update set pin_hash=excluded.pin_hash,failed_attempts=0,locked_until=null,updated_at=now();
  insert into public.wallets(user_id,balance) values(v_user,0) on conflict(user_id) do nothing;
  update public.delivery_partners
    set wallet_setup_status='pending_activation',wallet_pin_set_at=now(),wallet_activated_at=null,online=false,updated_at=now()
    where user_id=v_user;
  return 'pending_activation';
end;
$$;
revoke all on function public.delivery_partner_wallet_set_pin(text,text) from public;
grant execute on function public.delivery_partner_wallet_set_pin(text,text) to authenticated;

create or replace function public.set_delivery_partner_online(p_online boolean)
returns boolean
language plpgsql
security definer
set search_path = pg_catalog, public, auth
as $$
declare v_status text; v_wallet_status text;
begin
 if auth.uid() is null then raise exception 'Authentication required'; end if;
 select status,wallet_setup_status into v_status,v_wallet_status
 from public.delivery_partners where user_id=auth.uid() for update;
 if not found or v_status<>'approved' then raise exception 'Your Delivery Partner account is not approved'; end if;
 if v_wallet_status<>'active' then raise exception 'Your KAMPZA Wallet must be activated by Admin before going online'; end if;
 if not coalesce(p_online,false) and exists(
  select 1 from public.delivery_assignments where rider_id=auth.uid() and status not in ('delivered','cancelled','failed')
 ) then raise exception 'Finish your active delivery before going offline'; end if;
 update public.delivery_partners set online=coalesce(p_online,false),last_seen_at=now(),updated_at=now()
 where user_id=auth.uid();
 return p_online;
end;
$$;
