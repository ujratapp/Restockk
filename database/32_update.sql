-- Restockk update 32 (23 Dec 2026):
--  1. every order line keeps its place in the list (the order in which the outlet chose the goods), so the
--     store screen, the challan and "Mere Orders" show the same sequence as the WhatsApp message.
--  2. my_regulars(): products this outlet buys regularly and that are due again now, for the
--     "aaj iski zarurat nahin?" reminder.
-- Only adds things; older app versions keep working. Safe to run again.

-- ---------- 1. sequence of the goods ----------
-- place_order adds the lines one by one in the order they were chosen, so a counter is enough.
-- (lines that already exist are numbered in the order in which they were saved)
alter table public.order_lines add column if not exists seq bigserial;

-- split between two brands: the new line stays next to the line it came from
create or replace function public.split_line(p_line uuid, p_item uuid, p_qty numeric)
returns void language plpgsql security definer set search_path = public as $$
declare
  v_order uuid; v_status text; v_party uuid; v_item uuid; v_qty numeric; v_asked numeric; v_rate numeric;
  v_new_rate numeric; v_move_asked numeric; v_other uuid; v_seq bigint;
begin
  if coalesce(public.my_role(), '') not in ('admin','store','helper') then raise exception 'Not allowed'; end if;
  select o.id, o.status, o.party_id, l.item_id, l.qty, l.qty_ordered, l.rate, l.seq
    into v_order, v_status, v_party, v_item, v_qty, v_asked, v_rate, v_seq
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
    insert into order_lines (order_id, item_id, qty_ordered, qty, rate, seq)
      values (v_order, p_item, v_move_asked, p_qty, v_new_rate, v_seq);
  end if;

  update orders set total = (select coalesce(sum(amount), 0) from order_lines where order_id = v_order)
   where id = v_order;
  if v_status <> 'placed' then perform public.refresh_order_invoices(v_order); end if;
end $$;
revoke all on function public.split_line(uuid, uuid, numeric) from public, anon;
grant execute on function public.split_line(uuid, uuid, numeric) to authenticated;

-- ---------- 2. regular products that are due ----------
-- From the last 90 days of Restockk orders and real Tally bills of this outlet:
--   regular = bought on 4 or more days, on average at least once in 10 days, and not stopped
--   due     = as many days have passed as this outlet usually leaves between two purchases
-- so something taken every day is reminded every day, something weekly only when a week is nearly over.
create or replace function public.my_regulars()
returns table (product text, times int, every_days numeric, days_since int, usual_qty numeric)
language sql stable security definer set search_path = public as $$
  with today as (select (now() at time zone 'Asia/Kolkata')::date as d),
  hits as (
    select 'o' as src, public.item_group(i.name, i.unit) as product,
           (o.placed_at at time zone 'Asia/Kolkata')::date as d, sum(l.qty_ordered) as q
      from orders o
      join order_lines l on l.order_id = o.id
      join items i on i.id = l.item_id
     where o.party_id = public.my_party()
       and o.status not in ('rejected','cancelled')
       and not coalesce(o.booking, false) and not coalesce(o.opening, false)
       and o.placed_at > now() - interval '90 days'
     group by 2, 3
    union all
    select 'b', public.item_group(i.name, i.unit), e.vch_date, sum((x->>'qty')::numeric)
      from party_entries e
      cross join lateral jsonb_array_elements(case when jsonb_typeof(e.items) = 'array' then e.items else '[]'::jsonb end) x
      join items i on lower(i.tally_name) = lower(x->>'name') and i.firm_id = e.firm_id
     where e.party_id = public.my_party() and e.vch_date > current_date - 90
       and e.order_id is null and coalesce(x->>'charge', 'false') <> 'true'
     group by 2, 3
  ),
  -- orders and bills of the same goods must not count twice: use the one with more days
  per_src as (
    select product, src, count(*)::int as times,
           (max(d) - min(d))::numeric / greatest(count(*) - 1, 1) as gap
      from hits where product <> '' and q > 0 group by product, src
  ),
  best as (select distinct on (product) * from per_src order by product, times desc, src desc),
  last_at as (select product, max(d) as d from hits where q > 0 group by product),
  usual as (
    select product, percentile_disc(0.5) within group (order by q) as q
      from (select h.product, h.q, row_number() over (partition by h.product order by h.d desc, h.src desc) as k
              from hits h where h.q > 0) z
     where k <= 7 group by product
  )
  select b.product, b.times, round(b.gap, 1), t.d - a.d, u.q
    from best b join last_at a using (product) join usual u using (product) cross join today t
   where b.times >= 4 and b.gap <= 10
     and t.d - a.d >= greatest(1, round(b.gap * 0.8))
     and (select max(d) from last_at) - a.d <= greatest(14, b.gap * 4)   -- not stopped (counted from the outlet's latest goods)
   order by b.gap, b.times desc
$$;
revoke all on function public.my_regulars() from public, anon;
grant execute on function public.my_regulars() to authenticated;
