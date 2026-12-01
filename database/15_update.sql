-- Restockk update 15:
--  1. Outlets see ONE product for items with the same "Name shown to outlets" + unit
--     (e.g. Mayonnaise from 3 companies). The order takes the company that has stock.
--     All products show as available to outlets (no stock, no prices except machines).
--  2. Store manager / packer can change the company of an order line.
--  3. Tally bills are made only after "Push to invoice" (not in real time).
-- Run once in Supabase: SQL Editor -> paste all -> Run.

-- ---------- 1. one product per name + unit ----------
create or replace function public.item_group(p_name text, p_unit text)
returns text language sql immutable as $$
  select lower(regexp_replace(trim(coalesce(p_name, '')), '\s+', ' ', 'g')) || '|' || lower(trim(coalesce(p_unit, '')))
$$;

-- items an outlet can order
create or replace function public.item_orderable(i public.items)
returns boolean language sql stable as $$
  select i.visible and i.firm_id is not null and (i.on_request or i.rate > 0)
$$;

-- the best item of the same group for this quantity: enough stock first, then most stock
create or replace function public.pick_item(p_item uuid, p_qty numeric)
returns uuid language sql stable security definer set search_path = public as $$
  select o.id
    from items g join items o on public.item_group(o.name, o.unit) = public.item_group(g.name, g.unit)
   where g.id = p_item and public.item_orderable(o)
   order by (o.stock_qty >= coalesce(p_qty, 0)) desc, o.stock_qty desc, (o.id = p_item) desc
   limit 1
$$;
revoke all on function public.pick_item(uuid, numeric) from public, anon, authenticated;

create or replace function public.my_shop()
returns table (id uuid, name text, category text, unit text, rate numeric, image_url text,
               sort_order int, in_stock boolean, on_request boolean)
language sql stable security definer set search_path = public as $$
  select b.id, b.name, b.category, b.unit, public.rate_for(b.id, public.my_party()) as rate,
         coalesce(b.image_url, (select x.image_url from items x
                                 where public.item_group(x.name, x.unit) = b.grp and x.image_url is not null
                                 limit 1)) as image_url,
         b.sort_order, true as in_stock, b.on_request
    from (select distinct on (public.item_group(i.name, i.unit)) i.*, public.item_group(i.name, i.unit) as grp
            from items i
           where public.item_orderable(i) and public.my_party() is not null
           order by public.item_group(i.name, i.unit), i.stock_qty desc, i.id) b
$$;
revoke all on function public.my_shop() from public, anon;
grant execute on function public.my_shop() to authenticated;

-- place an order: the company with stock is chosen here; rates from the party's price level
create or replace function public.place_order(p_lines jsonb, p_note text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_party uuid := public.my_party();
  v_order uuid; v_no int; v_total numeric := 0; l jsonb; v_item uuid; q numeric;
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
    v_item := public.pick_item((l->>'item_id')::uuid, q);
    if v_item is null then raise exception 'An item in the cart is no longer available'; end if;
    insert into order_lines (order_id, item_id, qty_ordered, qty, rate)
      values (v_order, v_item, q, q, public.rate_for(v_item, v_party));
  end loop;
  if not exists (select 1 from order_lines where order_id = v_order) then raise exception 'Cart is empty'; end if;
  select coalesce(sum(amount), 0) into v_total from order_lines where order_id = v_order;
  update orders set total = v_total where id = v_order;
  return jsonb_build_object('id', v_order, 'order_no', v_no, 'total', v_total);
end $$;
revoke all on function public.place_order(jsonb, text) from public, anon;
grant execute on function public.place_order(jsonb, text) to authenticated;

-- ---------- 2. change the company of an order line ----------
-- for each line of the order: the other companies of the same product
create or replace function public.order_options(p_order uuid)
returns jsonb language sql stable security definer set search_path = public as $$
  select case when coalesce(public.my_role(), '') not in ('admin','store','helper') then '{}'::jsonb else
    coalesce(jsonb_object_agg(x.line_id::text, x.opts), '{}'::jsonb) end
    from (select l.id as line_id,
                 jsonb_agg(jsonb_build_object('id', o.id, 'name', o.name, 'tally_name', o.tally_name,
                           'stock', o.stock_qty, 'firm', f.name) order by o.stock_qty desc) as opts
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

create or replace function public.swap_line_item(p_line uuid, p_item uuid)
returns void language plpgsql security definer set search_path = public as $$
declare v_order uuid; v_status text; v_party uuid; v_rate numeric;
begin
  if coalesce(public.my_role(), '') not in ('admin','store','helper') then raise exception 'Not allowed'; end if;
  select o.id, o.status, o.party_id into v_order, v_status, v_party
    from order_lines l join orders o on o.id = l.order_id where l.id = p_line for update of o;
  if not found then raise exception 'Order line not found'; end if;
  if v_status not in ('placed','approved','packed') then
    raise exception 'The company can only be changed before dispatch';
  end if;
  if not exists (select 1 from order_lines l join items g on g.id = l.item_id join items o on o.id = p_item
                  where l.id = p_line and public.item_orderable(o)
                    and public.item_group(o.name, o.unit) = public.item_group(g.name, g.unit)) then
    raise exception 'That item is not the same product';
  end if;
  v_rate := public.rate_for(p_item, v_party);
  update order_lines set item_id = p_item, rate = case when v_rate > 0 then v_rate else rate end
   where id = p_line;
  update orders set total = (select coalesce(sum(amount), 0) from order_lines where order_id = v_order)
   where id = v_order;
  if v_status <> 'placed' then perform public.refresh_order_invoices(v_order); end if;
end $$;
revoke all on function public.swap_line_item(uuid, uuid) from public, anon;
grant execute on function public.swap_line_item(uuid, uuid) to authenticated;

-- ---------- 3. Push to invoice ----------
alter table public.order_invoices add column if not exists pushed_at timestamptz;
-- bills already made / tried before this update carry on as before
update public.order_invoices set pushed_at = coalesce(sent_at, now())
 where pushed_at is null and (status <> 'pending' or tally_guid is not null);

-- a new firm bill of an order that was already pushed goes with it
create or replace function public.refresh_order_invoices(p_order uuid)
returns void language plpgsql security definer set search_path = public as $$
declare r record; v_pushed timestamptz;
begin
  select max(pushed_at) into v_pushed from order_invoices where order_id = p_order;
  for r in
    select i.firm_id, sum(l.amount) as amt
      from order_lines l join items i on i.id = l.item_id
     where l.order_id = p_order and l.qty > 0
     group by i.firm_id
  loop
    insert into order_invoices (order_id, firm_id, amount, status, pushed_at)
      values (p_order, r.firm_id, r.amt, 'pending', v_pushed)
    on conflict (order_id, firm_id) do update
      set amount = excluded.amount, status = 'pending', error = null;
  end loop;
  update order_invoices oi set status = 'cancel', amount = 0, error = null
   where oi.order_id = p_order and oi.status in ('sent','error') and oi.tally_guid is not null
     and not exists (select 1 from order_lines l join items i on i.id = l.item_id
                      where l.order_id = p_order and l.qty > 0 and i.firm_id = oi.firm_id);
  delete from order_invoices oi
   where oi.order_id = p_order and oi.tally_guid is null
     and not exists (select 1 from order_lines l join items i on i.id = l.item_id
                      where l.order_id = p_order and l.qty > 0 and i.firm_id = oi.firm_id);
  update orders set tally_status = case
      when exists (select 1 from order_invoices where order_id = p_order and status = 'error') then 'error'
      when exists (select 1 from order_invoices where order_id = p_order and status in ('pending','cancel')) then 'pending'
      else 'sent' end
   where id = p_order;
end $$;
revoke all on function public.refresh_order_invoices(uuid) from public, anon, authenticated;

-- the store computer only gets bills that were pushed
create or replace function public.tally_invoice_queue(p_target text)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare r jsonb;
begin
  if not public.is_staff() then raise exception 'Only the store can do this'; end if;
  select coalesce(jsonb_agg(q order by q.order_no), '[]') into r from (
    select oi.order_id, oi.firm_id, oi.amount, o.order_no,
           case when oi.status = 'sent' then 'pending' else oi.status end as status,
           case when oi.tally_target = p_target then oi.tally_guid end as tally_guid,
           to_char(coalesce(o.approved_at, o.placed_at) at time zone 'Asia/Kolkata', 'YYYYMMDD') as bill_date,
           p.tally_ledger as party_ledger, p.name as party_name,
           (select coalesce(jsonb_agg(jsonb_build_object('item', i.tally_name, 'unit', i.unit,
                    'qty', l.qty, 'rate', l.rate, 'amount', l.amount) order by i.tally_name), '[]')
              from order_lines l join items i on i.id = l.item_id
             where l.order_id = oi.order_id and i.firm_id = oi.firm_id and l.qty > 0) as lines
      from order_invoices oi
      join orders o on o.id = oi.order_id
      join parties p on p.id = o.party_id
     where (oi.status = 'pending' and oi.pushed_at is not null and o.status in ('approved','packed','dispatched'))
        or (oi.status = 'cancel' and oi.tally_target = p_target)
        or (p_target = 'live' and oi.status = 'sent' and oi.tally_target = 'test'
            and o.status in ('approved','packed','dispatched'))
  ) q;
  return r;
end $$;
revoke all on function public.tally_invoice_queue(text) from public, anon;
grant execute on function public.tally_invoice_queue(text) to authenticated;

-- how many orders are waiting for "Push to invoice"
create or replace function public.tally_push_waiting()
returns int language sql stable security definer set search_path = public as $$
  select case when not public.is_staff() then 0 else
    (select count(distinct oi.order_id)::int from order_invoices oi join orders o on o.id = oi.order_id
      where oi.pushed_at is null and oi.status = 'pending' and o.status in ('approved','packed','dispatched')) end
$$;
revoke all on function public.tally_push_waiting() from public, anon;
grant execute on function public.tally_push_waiting() to authenticated;

-- "Push to invoice": release all waiting bills to Tally; returns the number of orders
create or replace function public.tally_push_invoices()
returns int language plpgsql security definer set search_path = public as $$
declare v int;
begin
  if not public.is_staff() then raise exception 'Only the owner or store manager can do this'; end if;
  select count(distinct oi.order_id) into v from order_invoices oi join orders o on o.id = oi.order_id
   where oi.pushed_at is null and oi.status = 'pending' and o.status in ('approved','packed','dispatched');
  update order_invoices oi set pushed_at = now()
    from orders o
   where o.id = oi.order_id and oi.pushed_at is null and oi.status = 'pending'
     and o.status in ('approved','packed','dispatched');
  return v;
end $$;
revoke all on function public.tally_push_invoices() from public, anon;
grant execute on function public.tally_push_invoices() to authenticated;
