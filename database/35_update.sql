-- Restockk database update 35: the store adds goods the outlet forgot, on the approve screen
alter table public.order_lines add column if not exists by_store boolean not null default false;

-- what the store can add to this outlet's order (brands shown as the brand: Sprite Can …)
create or replace function public.store_item_choices(p_order uuid)
returns table(id uuid, is_variant boolean, name text, tally_name text, unit text, stock_qty numeric, rate numeric)
language sql stable security definer set search_path = public as $$
  with o as (select party_id from orders where id = p_order)
  select i.id, false, i.name, i.tally_name, coalesce(nullif(trim(i.outlet_unit), ''), i.unit), i.stock_qty,
         public.rate_for(i.id, (select party_id from o))
    from items i
   where public.is_staff() and public.item_orderable(i)
     and (i.only_parties is null or (select party_id from o) = any(i.only_parties))
     and not exists (select 1 from item_variants v where v.item_id = i.id and v.active)
  union all
  select v.id, true, v.name, i.tally_name, coalesce(nullif(trim(i.outlet_unit), ''), i.unit), i.stock_qty,
         public.rate_for(i.id, (select party_id from o))
    from item_variants v join items i on i.id = v.item_id
   where public.is_staff() and v.active and public.item_orderable(i)
     and (i.only_parties is null or (select party_id from o) = any(i.only_parties))
$$;

create or replace function public.store_add_line(p_order uuid, p_id uuid, p_qty numeric)
returns uuid language plpgsql security definer set search_path = public as $$
declare v_status text; v_party uuid; v_item uuid; v_var text; v_line uuid; v_rate numeric;
begin
  if not public.is_staff() then raise exception 'Only the store can add goods'; end if;
  select status, party_id into v_status, v_party from orders where id = p_order for update;
  if not found then raise exception 'Order not found'; end if;
  if v_status not in ('placed','approved','packed') then
    raise exception 'Goods can only be added before dispatch';
  end if;
  if p_qty is null or p_qty <= 0 then raise exception 'Enter the quantity'; end if;
  select v.item_id, v.name into v_item, v_var from item_variants v where v.id = p_id and v.active;
  if v_item is null then
    v_var := null;
    select i.id into v_item from items i where i.id = p_id and public.item_orderable(i);
  end if;
  if v_item is null then raise exception 'That item is not available'; end if;
  v_rate := coalesce(public.rate_for(v_item, v_party), 0);
  -- already on the list: add to that line
  select id into v_line from order_lines
   where order_id = p_order and item_id = v_item and variant is not distinct from v_var limit 1;
  if v_line is not null then
    update order_lines set qty = qty + p_qty, packed = false where id = v_line;
  else
    insert into order_lines (order_id, item_id, qty_ordered, qty, rate, variant, by_store)
      values (p_order, v_item, 0, p_qty, v_rate, v_var, true)
      returning id into v_line;
  end if;
  update orders set total = (select coalesce(sum(amount), 0) from order_lines where order_id = p_order)
   where id = p_order;
  if v_status <> 'placed' then perform public.refresh_order_invoices(p_order); end if;
  return v_line;
end $$;

grant execute on function public.store_item_choices(uuid) to authenticated;
grant execute on function public.store_add_line(uuid, uuid, numeric) to authenticated;
