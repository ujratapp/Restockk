-- Restockk update 17 (27 Nov 2026)
--  1. SPLIT: the manager / packer can send part of an order line from another brand / firm
--     (e.g. 10 Mayonnaise = 6 Cremica + 4 Everplus). Bills follow the brands actually sent.
--  2. AUTO-JOIN: a NEW item from Tally that has the same Tally name as an item of the other firm
--     takes that item's outlet name, outlet unit, category, photo and settings, so it joins
--     the same product for outlets by itself.
--  3. EXCLUSIVE PRODUCTS: a product can be shown only to chosen outlets (Items -> "Only for these outlets").
--     Empty = all outlets. Applies to all brands of the product.
-- Run AFTER 16_update.sql. Supabase: SQL Editor -> paste ALL of this -> Run. Safe to run again.

alter table public.items add column if not exists only_parties uuid[];   -- null = all outlets (see part 3)

-- ---------- 1. split an order line ----------
create or replace function public.split_line(p_line uuid, p_item uuid, p_qty numeric)
returns void language plpgsql security definer set search_path = public as $$
declare
  v_order uuid; v_status text; v_party uuid; v_item uuid; v_qty numeric; v_asked numeric; v_rate numeric;
  v_new_rate numeric; v_move_asked numeric; v_other uuid;
begin
  if coalesce(public.my_role(), '') not in ('admin','store','helper') then raise exception 'Not allowed'; end if;
  select o.id, o.status, o.party_id, l.item_id, l.qty, l.qty_ordered, l.rate
    into v_order, v_status, v_party, v_item, v_qty, v_asked, v_rate
    from order_lines l join orders o on o.id = l.order_id where l.id = p_line for update of o;
  if not found then raise exception 'Order line not found'; end if;
  if v_status not in ('placed','approved','packed') then
    raise exception 'The brand can only be changed before dispatch';
  end if;
  if p_item = v_item then raise exception 'Choose a different brand'; end if;
  if p_qty is null or p_qty <= 0 then raise exception 'Enter the quantity to send from the other brand'; end if;
  if p_qty >= v_qty then raise exception 'For the full quantity use "Send all from here"'; end if;
  if not exists (select 1 from items g join items o on o.id = p_item
                  where g.id = v_item and public.item_orderable(o)
                    and public.item_group(o.name, o.unit) = public.item_group(g.name, g.unit)) then
    raise exception 'That item is not the same product';
  end if;

  v_new_rate := public.rate_for(p_item, v_party);
  if coalesce(v_new_rate, 0) <= 0 then v_new_rate := v_rate; end if;
  v_move_asked := least(p_qty, v_asked);

  -- the first brand keeps the rest
  update order_lines
     set qty = qty - p_qty,
         qty_ordered = qty_ordered - v_move_asked,
         packed_qty = case when packed_qty is null then null
                           when packed_qty >= qty - p_qty then null else packed_qty end
   where id = p_line;

  -- the other brand gets the part (added to its line if the order already has it)
  select id into v_other from order_lines where order_id = v_order and item_id = p_item and id <> p_line limit 1;
  if v_other is not null then
    update order_lines set qty = qty + p_qty, qty_ordered = qty_ordered + v_move_asked, packed = false
     where id = v_other;
  else
    insert into order_lines (order_id, item_id, qty_ordered, qty, rate)
      values (v_order, p_item, v_move_asked, p_qty, v_new_rate);
  end if;

  update orders set total = (select coalesce(sum(amount), 0) from order_lines where order_id = v_order)
   where id = v_order;
  if v_status <> 'placed' then perform public.refresh_order_invoices(v_order); end if;
end $$;
revoke all on function public.split_line(uuid, uuid, numeric) from public, anon;
grant execute on function public.split_line(uuid, uuid, numeric) to authenticated;

-- order_options also returns the outlet unit and the Tally unit (for the Change brand / Split screen)
create or replace function public.order_options(p_order uuid)
returns jsonb language sql stable security definer set search_path = public as $$
  select case when coalesce(public.my_role(), '') not in ('admin','store','helper') then '{}'::jsonb else
    coalesce(jsonb_object_agg(x.line_id::text, x.opts), '{}'::jsonb) end
    from (select l.id as line_id,
                 jsonb_agg(jsonb_build_object('id', o.id, 'name', o.name, 'tally_name', o.tally_name,
                           'stock', o.stock_qty, 'firm', f.name, 'unit', o.unit) order by o.stock_qty desc) as opts
            from order_lines l
            join items g on g.id = l.item_id
            join items o on public.item_group(o.name, o.unit) = public.item_group(g.name, g.unit)
                        and o.id <> g.id and public.item_orderable(o)
            left join firms f on f.id = o.firm_id
           where l.order_id = p_order
           group by l.id) x
$$;
revoke all on function public.order_options(uuid) from public, anon;
grant execute on function public.order_options(uuid) to authenticated;

-- ---------- 2. auto-join new items from Tally ----------
create or replace function public.tally_sync_firm(p_firm uuid, p_items jsonb, p_parties jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  x jsonb; v_item uuid; v_party uuid; lv text; n_new int := 0; n_upd int := 0; n_par int := 0;
  tw record;
begin
  if not public.is_staff() then raise exception 'Only the store manager can sync'; end if;
  for x in select * from jsonb_array_elements(coalesce(p_items, '[]')) loop
    select id into v_item from items where firm_id = p_firm and tally_name = x->>'name';
    if v_item is null then
      -- the same product in another firm? (same Tally name, spaces and capitals ignored)
      select t.name, t.outlet_unit, t.category, t.image_url, t.visible, t.on_request, t.sort_order, t.only_parties
        into tw
        from items t
       where t.firm_id is distinct from p_firm
         and lower(regexp_replace(trim(t.tally_name), '\s+', ' ', 'g'))
           = lower(regexp_replace(trim(x->>'name'), '\s+', ' ', 'g'))
       order by t.updated_at desc
       limit 1;
      if found then
        insert into items (firm_id, tally_name, name, category, unit, rate, stock_qty, tally_group,
                           visible, on_request, image_url, sort_order, outlet_unit, only_parties, synced_at)
        values (p_firm, x->>'name', tw.name, tw.category,
                coalesce(nullif(x->>'unit', ''), 'Nos'), coalesce((x->>'rate')::numeric, 0),
                coalesce((x->>'stock')::numeric, 0), x->>'group', tw.visible, tw.on_request,
                tw.image_url, tw.sort_order, tw.outlet_unit, tw.only_parties, now())
        returning id into v_item;
      else
        insert into items (firm_id, tally_name, name, category, unit, rate, stock_qty, tally_group,
                           visible, synced_at)
        values (p_firm, x->>'name', x->>'name', public.app_category(x->>'group', x->>'name'),
                coalesce(nullif(x->>'unit', ''), 'Nos'), coalesce((x->>'rate')::numeric, 0),
                coalesce((x->>'stock')::numeric, 0), x->>'group', true, now())
        returning id into v_item;
      end if;
      n_new := n_new + 1;
    else
      update items set unit = coalesce(nullif(x->>'unit', ''), unit),
                       rate = coalesce((x->>'rate')::numeric, 0),
                       stock_qty = coalesce((x->>'stock')::numeric, 0),
                       tally_group = x->>'group', synced_at = now(), updated_at = now()
       where id = v_item;
      n_upd := n_upd + 1;
    end if;
    delete from item_prices where item_id = v_item;
    for lv in select * from jsonb_object_keys(coalesce(x->'levels', '{}')) loop
      insert into item_prices (item_id, level, rate) values (v_item, lv, (x->'levels'->>lv)::numeric);
    end loop;
  end loop;
  for x in select * from jsonb_array_elements(coalesce(p_parties, '[]')) loop
    select id into v_party from parties where lower(tally_ledger) = lower(x->>'name');
    if v_party is null then
      insert into parties (name, tally_ledger) values (x->>'name', x->>'name') returning id into v_party;
    end if;
    insert into party_balances (party_id, firm_id, outstanding, synced_at)
      values (v_party, p_firm, coalesce((x->>'balance')::numeric, 0), now())
    on conflict (party_id, firm_id) do update set outstanding = excluded.outstanding, synced_at = now();
    n_par := n_par + 1;
  end loop;
  insert into settings (key, value) values ('last_sync', now()::text)
    on conflict (key) do update set value = excluded.value;
  return jsonb_build_object('new_items', n_new, 'updated_items', n_upd, 'parties', n_par);
end $$;
revoke all on function public.tally_sync_firm(uuid, jsonb, jsonb) from public, anon;
grant execute on function public.tally_sync_firm(uuid, jsonb, jsonb) to authenticated;

-- ---------- 3. exclusive products ----------
alter table public.items add column if not exists only_parties uuid[];   -- null = all outlets

-- set the outlets for a product (all brands / firms with the same outlet name)
create or replace function public.set_item_outlets(p_item uuid, p_parties uuid[])
returns int language plpgsql security definer set search_path = public as $$
declare v int;
begin
  if not public.is_staff() then raise exception 'Only the owner or store manager can do this'; end if;
  update items i set only_parties = case when coalesce(cardinality(p_parties), 0) = 0 then null else p_parties end,
                     updated_at = now()
    from items g
   where g.id = p_item and public.item_group(i.name, i.unit) = public.item_group(g.name, g.unit);
  get diagnostics v = row_count;
  return v;
end $$;
revoke all on function public.set_item_outlets(uuid, uuid[]) from public, anon;
grant execute on function public.set_item_outlets(uuid, uuid[]) to authenticated;

-- the shop: hide products that are only for other outlets
create or replace function public.my_shop()
returns table (id uuid, name text, category text, unit text, rate numeric, image_url text,
               sort_order int, in_stock boolean, on_request boolean)
language sql stable security definer set search_path = public as $$
  select b.id, b.name, b.category,
         coalesce((select x.outlet_unit from items x
                    where public.item_group(x.name, x.unit) = b.grp and nullif(trim(x.outlet_unit), '') is not null
                    limit 1), b.unit) as unit,
         public.rate_for(b.id, public.my_party()) as rate,
         coalesce(b.image_url, (select x.image_url from items x
                                 where public.item_group(x.name, x.unit) = b.grp and x.image_url is not null
                                 limit 1)) as image_url,
         b.sort_order, true as in_stock, b.on_request
    from (select distinct on (public.item_group(i.name, i.unit)) i.*, public.item_group(i.name, i.unit) as grp
            from items i
           where public.item_orderable(i) and public.my_party() is not null
             and (i.only_parties is null or public.my_party() = any(i.only_parties))
           order by public.item_group(i.name, i.unit), i.stock_qty desc, i.id) b
$$;
revoke all on function public.my_shop() from public, anon;
grant execute on function public.my_shop() to authenticated;

-- check: should show 1, 1 and 1
select (select count(*) from pg_proc where proname = 'split_line') as split_ready,
       (select count(*) from pg_proc where proname = 'tally_sync_firm') as sync_ready,
       (select count(*) from pg_proc where proname = 'set_item_outlets') as outlets_ready;
