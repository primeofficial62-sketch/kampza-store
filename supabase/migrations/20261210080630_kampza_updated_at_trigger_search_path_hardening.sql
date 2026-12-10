
create or replace function public.kampza_touch_updated_at()
returns trigger language plpgsql
set search_path=pg_catalog,public
as $$
begin
 new.updated_at:=now();
 return new;
end $$;
