-- Restockk update 33 (24 Dec 2026)
-- 1. An item limited to some outlets (only_parties) is never picked for other outlets' orders
--    (it already did not show in their shop). Store / owner can still switch a line to it.
create or replace function public.pick_item(p_item uuid, p_qty numeric)
returns uuid language sql stable security definer set search_path = public as $$
  select o.id
    from items g join items o on public.item_group(o.name, o.unit) = public.item_group(g.name, g.unit)
   where g.id = p_item and public.item_orderable(o)
     and (o.only_parties is null or public.my_party() is null or public.my_party() = any(o.only_parties))
   order by (o.stock_qty >= coalesce(p_qty, 0)) desc, o.stock_qty desc, (o.id = p_item) desc
   limit 1
$$;
-- 2. 4-piece buns ("Bun 4 Pcs" local bakery, "Bun 4" (4pc Per Packet)") are only a stand-in the store
--    gives when the 15-pc packet is out: not orderable by outlets (empty only_parties = no outlet).
update public.items set only_parties = '{}'
 where id in ('564af427-88ce-411d-9257-ce83f11ce10f', '3765b873-d53c-4d59-b2a7-12e0b88fb0f1');
