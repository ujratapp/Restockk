-- Restockk update 29 (19 Dec 2026): outlets can't read the items table (prices / stock),
-- so this gives them only the names and units of the items in their own orders
-- (Mere Orders list and its WhatsApp share).
create or replace function public.my_order_item_names()
returns table(item_id uuid, name text, unit text)
language sql stable security definer set search_path = public as $$
  select distinct i.id, i.name,
         coalesce(nullif(trim(i.outlet_unit), ''),
                  (select nullif(trim(x.outlet_unit), '') from items x
                    where public.item_group(x.name, x.unit) = public.item_group(i.name, i.unit)
                      and nullif(trim(x.outlet_unit), '') is not null limit 1),
                  i.unit)
    from order_lines l join orders o on o.id = l.order_id join items i on i.id = l.item_id
   where o.party_id = public.my_party()
$$;
revoke all on function public.my_order_item_names() from public, anon;
grant execute on function public.my_order_item_names() to authenticated;
