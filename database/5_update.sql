-- =====================================================================
-- WrapStock database update 5: price levels, "on request" items, Tally sync.
-- Run AFTER 4_update.sql. Supabase > SQL Editor > New query > paste all > Run. Safe to run again.
-- =====================================================================

-- normal price level of each firm in Tally (Classic Food: Wholesale, Khatri: Common)
alter table public.firms add column if not exists normal_level text not null default 'Common';
update public.firms set normal_level = 'Wholesale' where name = 'Classic Food' and normal_level = 'Common';

-- items: "on request" = always available (equipment etc.), price can be set at approval
alter table public.items add column if not exists on_request boolean not null default false;
alter table public.items add column if not exists tally_group text;

-- other price levels (e.g. Indore) per item
create table if not exists public.item_prices (
  item_id uuid not null references public.items(id) on delete cascade,
  level text not null,
  rate numeric(12,2) not null,
  primary key (item_id, level)
);
alter table public.item_prices enable row level security;
drop policy if exists p_iprice_read on public.item_prices;
create policy p_iprice_read on public.item_prices for select to authenticated
  using (public.my_role() in ('admin','store','helper','unit'));
drop policy if exists p_iprice_write on public.item_prices;
create policy p_iprice_write on public.item_prices for all to authenticated
  using (public.is_staff()) with check (public.is_staff());
grant select, insert, update, delete on public.item_prices to authenticated;

-- party's special price level (null = normal rates), e.g. 'Indore' for Sohar Enterprises Indore
alter table public.parties add column if not exists price_level text;

-- rate of an item for a party: special level if the item has one, else the normal rate
create or replace function public.rate_for(p_item uuid, p_party uuid)
returns numeric language sql stable security definer set search_path = public as $$
  select coalesce(
    (select ip.rate from item_prices ip join parties pa on pa.id = p_party
      where ip.item_id = p_item and pa.price_level is not null and ip.level = pa.price_level),
    (select rate from items where id = p_item), 0)
$$;
revoke all on function public.rate_for(uuid, uuid) from public, anon, authenticated;

-- what MY shop shows (party login): my rates, in stock yes/no, on request
create or replace function public.my_shop()
returns table (id uuid, name text, category text, unit text, rate numeric, image_url text,
               sort_order int, in_stock boolean, on_request boolean)
language sql stable security definer set search_path = public as $$
  select i.id, i.name, i.category, i.unit, public.rate_for(i.id, public.my_party()) as rate,
         i.image_url, i.sort_order, (i.on_request or i.stock_qty > 0) as in_stock, i.on_request
    from items i
   where i.visible and i.firm_id is not null
     and (i.on_request or i.rate > 0)
     and public.my_party() is not null
$$;
revoke all on function public.my_shop() from public, anon;
grant execute on function public.my_shop() to authenticated;

-- place an order: rates from the party's price level (never from the phone)
create or replace function public.place_order(p_lines jsonb, p_note text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_party uuid := public.my_party();
  v_order uuid; v_no int; v_total numeric := 0; l jsonb; it record; q numeric;
begin
  if v_party is null then raise exception 'Not a party login'; end if;
  if not exists (select 1 from parties where id = v_party and active) then
    raise exception 'Ordering is switched off for this outlet. Please call the store.';
  end if;
  if jsonb_array_length(coalesce(p_lines, '[]')) = 0 then raise exception 'Cart is empty'; end if;
  insert into orders (party_id, note) values (v_party, nullif(trim(p_note), ''))
    returning id, order_no into v_order, v_no;
  for l in select * from jsonb_array_elements(p_lines) loop
    q := (l->>'qty')::numeric;
    if q is null or q <= 0 then continue; end if;
    select id, visible, on_request, rate into it from items where id = (l->>'item_id')::uuid;
    if not found or not it.visible or (not it.on_request and it.rate <= 0) then
      raise exception 'An item in the cart is no longer available';
    end if;
    insert into order_lines (order_id, item_id, qty_ordered, qty, rate)
      values (v_order, it.id, q, q, public.rate_for(it.id, v_party));
  end loop;
  if not exists (select 1 from order_lines where order_id = v_order) then raise exception 'Cart is empty'; end if;
  select coalesce(sum(amount), 0) into v_total from order_lines where order_id = v_order;
  update orders set total = v_total where id = v_order;
  return jsonb_build_object('id', v_order, 'order_no', v_no, 'total', v_total);
end $$;

-- approve / change: the manager may also change the RATE of a line
create or replace function public.approve_order(p_id uuid, p_lines jsonb default '[]', p_note text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_total numeric; l jsonb;
begin
  if not public.is_staff() then raise exception 'Only the store manager can approve'; end if;
  perform 1 from orders where id = p_id and status in ('placed','approved') for update;
  if not found then raise exception 'Order is not waiting for approval'; end if;
  for l in select * from jsonb_array_elements(coalesce(p_lines, '[]')) loop
    update order_lines set qty = greatest(coalesce((l->>'qty')::numeric, qty), 0),
                           rate = greatest(coalesce((l->>'rate')::numeric, rate), 0)
     where id = (l->>'line_id')::uuid and order_id = p_id;
  end loop;
  if exists (select 1 from order_lines where order_id = p_id and qty > 0 and rate <= 0) then
    raise exception 'Enter the price for every item being sent';
  end if;
  select coalesce(sum(amount), 0) into v_total from order_lines where order_id = p_id;
  update orders set status = 'approved', total = v_total,
         approved_by = coalesce(approved_by, auth.uid()), approved_at = coalesce(approved_at, now()),
         store_note = coalesce(nullif(trim(p_note), ''), store_note)
   where id = p_id;
  perform public.refresh_order_invoices(p_id);
  return jsonb_build_object('total', v_total);
end $$;

create or replace function public.change_order(p_id uuid, p_lines jsonb, p_note text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_total numeric; l jsonb;
begin
  if not public.is_staff() then raise exception 'Only the store manager can change an order'; end if;
  perform 1 from orders where id = p_id and status in ('approved','packed','dispatched') for update;
  if not found then raise exception 'Order not found'; end if;
  for l in select * from jsonb_array_elements(coalesce(p_lines, '[]')) loop
    update order_lines set qty = greatest(coalesce((l->>'qty')::numeric, qty), 0),
                           rate = greatest(coalesce((l->>'rate')::numeric, rate), 0)
     where id = (l->>'line_id')::uuid and order_id = p_id;
  end loop;
  if exists (select 1 from order_lines where order_id = p_id and qty > 0 and rate <= 0) then
    raise exception 'Enter the price for every item being sent';
  end if;
  select coalesce(sum(amount), 0) into v_total from order_lines where order_id = p_id;
  update orders set total = v_total, store_note = coalesce(nullif(trim(p_note), ''), store_note)
   where id = p_id;
  perform public.refresh_order_invoices(p_id);
  return jsonb_build_object('total', v_total);
end $$;

-- Tally sync: one call per firm with everything read from Tally (store computer).
-- p_items: [{"name","group","unit","stock","rate","levels":{"Indore":230}}]
-- p_parties: [{"name","balance"}]
create or replace function public.tally_sync_firm(p_firm uuid, p_items jsonb, p_parties jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  x jsonb; v_item uuid; v_party uuid; lv text; n_new int := 0; n_upd int := 0; n_par int := 0;
begin
  if not public.is_staff() then raise exception 'Only the store manager can sync'; end if;
  for x in select * from jsonb_array_elements(coalesce(p_items, '[]')) loop
    select id into v_item from items where firm_id = p_firm and tally_name = x->>'name';
    if v_item is null then
      insert into items (firm_id, tally_name, name, category, unit, rate, stock_qty, tally_group,
                         visible, synced_at)
      values (p_firm, x->>'name', x->>'name', coalesce(nullif(x->>'group', ''), 'Other'),
              coalesce(nullif(x->>'unit', ''), 'Nos'), coalesce((x->>'rate')::numeric, 0),
              coalesce((x->>'stock')::numeric, 0), x->>'group', true, now())
      returning id into v_item;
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
