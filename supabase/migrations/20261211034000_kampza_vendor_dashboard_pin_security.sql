create table if not exists public.vendor_dashboard_security (
  user_id uuid primary key references auth.users(id) on delete cascade,
  pin_hash text not null,
  failed_attempts integer not null default 0,
  locked_until timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

alter table public.vendor_dashboard_security enable row level security;
revoke all on table public.vendor_dashboard_security from public, anon, authenticated, service_role;

create or replace function public.vendor_dashboard_pin_status()
returns boolean
language plpgsql stable security definer
set search_path = pg_catalog, public
as $$
declare v_user uuid := auth.uid(); v_status text;
begin
  if v_user is null then return false; end if;
  select status into v_status from public.vendors where user_id=v_user;
  if v_status <> 'approved' then return false; end if;
  return exists(select 1 from public.vendor_dashboard_security where user_id=v_user);
end;
$$;

create or replace function public.vendor_dashboard_set_pin(p_pin text, p_confirm_pin text)
returns boolean
language plpgsql security definer
set search_path = pg_catalog, public, extensions
as $$
declare v_user uuid := auth.uid();
begin
  if v_user is null then raise exception 'Please sign in again.'; end if;
  if p_pin is null or p_confirm_pin is null or p_pin !~ '^[0-9]{4}$' or p_confirm_pin !~ '^[0-9]{4}$' then
    raise exception 'Your dashboard PIN must contain exactly four digits.';
  end if;
  if p_pin <> p_confirm_pin then raise exception 'The dashboard PINs do not match.'; end if;
  if not exists(select 1 from public.vendors where user_id=v_user and status='approved') then
    raise exception 'Only approved vendors can create a dashboard PIN.';
  end if;
  insert into public.vendor_dashboard_security(user_id,pin_hash)
  values(v_user,extensions.crypt(p_pin,extensions.gen_salt('bf',12)))
  on conflict(user_id) do nothing;
  if not found then raise exception 'A dashboard PIN already exists. Contact KAMPZA support if you need to reset it.'; end if;
  return true;
end;
$$;

create or replace function public.vendor_dashboard_verify_pin(p_pin text)
returns boolean
language plpgsql security definer
set search_path = pg_catalog, public, extensions
as $$
declare v_user uuid := auth.uid(); v_row public.vendor_dashboard_security%rowtype;
begin
  if v_user is null then raise exception 'Please sign in again.'; end if;
  if p_pin is null or p_pin !~ '^[0-9]{4}$' then return false; end if;
  if not exists(select 1 from public.vendors where user_id=v_user and status='approved') then
    raise exception 'Only approved vendors can access the dashboard.';
  end if;
  select * into v_row from public.vendor_dashboard_security where user_id=v_user for update;
  if not found then return false; end if;
  if v_row.locked_until is not null and v_row.locked_until > now() then
    raise exception 'Too many incorrect attempts. Try again after the temporary security lock expires.';
  end if;
  if extensions.crypt(p_pin,v_row.pin_hash)=v_row.pin_hash then
    update public.vendor_dashboard_security set failed_attempts=0,locked_until=null,updated_at=now() where user_id=v_user;
    return true;
  end if;
  update public.vendor_dashboard_security
     set failed_attempts=failed_attempts+1,
         locked_until=case when failed_attempts+1>=5 then now()+interval '15 minutes' else null end,
         updated_at=now()
   where user_id=v_user;
  return false;
end;
$$;

revoke all on function public.vendor_dashboard_pin_status() from public, anon;
revoke all on function public.vendor_dashboard_set_pin(text,text) from public, anon;
revoke all on function public.vendor_dashboard_verify_pin(text) from public, anon;
grant execute on function public.vendor_dashboard_pin_status() to authenticated;
grant execute on function public.vendor_dashboard_set_pin(text,text) to authenticated;
grant execute on function public.vendor_dashboard_verify_pin(text) to authenticated;
