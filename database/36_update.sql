-- Restockk database update 36: packers see whose order it is (name, phone, address only)
create or replace function public.order_party_names()
returns table(id uuid, name text, phone text, address text)
language sql stable security definer set search_path = public as $$
  select p.id, p.name, p.phone, p.address from parties p
   where coalesce(public.my_role(), '') in ('admin','store','helper')
$$;
grant execute on function public.order_party_names() to authenticated;
