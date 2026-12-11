-- Fix Messages list access without exposing auth.users.
-- The function is SECURITY DEFINER but only returns the other participant
-- for conversations involving the currently authenticated user.
create or replace function public.chat_list()
returns table(
  conv_id uuid,
  other_name text,
  last_text text,
  unread integer,
  as_vendor boolean
)
language sql
stable
security definer
set search_path = pg_catalog, public
as $function$
  select
    c.id,
    coalesce(
      nullif(u.raw_user_meta_data->>'full_name',''),
      nullif(u.raw_user_meta_data->>'name',''),
      nullif(u.email,''),
      'KAMPZA user'
    ) as other_name,
    c.last_text,
    case
      when c.buyer_id = auth.uid() then c.buyer_unread
      else c.vendor_unread
    end as unread,
    (c.vendor_id = auth.uid()) as as_vendor
  from public.conversations as c
  left join auth.users as u
    on u.id = case
      when c.buyer_id = auth.uid() then c.vendor_id
      else c.buyer_id
    end
  where auth.uid() is not null
    and (c.buyer_id = auth.uid() or c.vendor_id = auth.uid())
  order by c.last_message_at desc nulls last, c.created_at desc;
$function$;

revoke all on function public.chat_list() from public;
revoke all on function public.chat_list() from anon;
grant execute on function public.chat_list() to authenticated;
