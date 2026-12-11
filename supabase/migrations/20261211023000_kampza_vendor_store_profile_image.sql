alter table public.vendors
  add column if not exists store_image_url text;

create or replace function public.vendor_update_store_image(p_image_url text)
returns text
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
declare
  v_user uuid := auth.uid();
  v_url text := nullif(btrim(p_image_url), '');
begin
  if v_user is null then
    raise exception 'Please sign in again.';
  end if;

  if v_url is not null and (
    length(v_url) > 600 or
    v_url not like '/api/b2-public?key=store-profiles/' || v_user::text || '/%'
  ) then
    raise exception 'Invalid store image path.';
  end if;

  update public.vendors
     set store_image_url = v_url,
         updated_at = now()
   where user_id = v_user
     and status = 'approved';

  if not found then
    raise exception 'Approved vendor profile not found.';
  end if;

  return coalesce(v_url, '');
end;
$$;

revoke all on function public.vendor_update_store_image(text) from public, anon;
grant execute on function public.vendor_update_store_image(text) to authenticated;
