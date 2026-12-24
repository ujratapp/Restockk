-- Restockk update 34 (24 Dec 2026): BRAND VARIANTS
-- One Tally stock item can be sold to outlets as several products (brands), e.g. Tally
-- "Cold Drink 200ml Coca Cola" = Coca Cola Can, Sprite Can, Thums Up Can. Each variant is its own
-- product in the outlet shop (name, Hindi name, box size, photo); it is billed as its Tally item,
-- and the order line remembers the brand (order_lines.variant) for the store, challan and WhatsApp.

create table if not exists public.item_variants (
  id uuid primary key default gen_random_uuid(),
  item_id uuid not null references public.items(id) on delete cascade,
  name text not null,
  name_hi text,
  box_qty int,
  image_url text,
  category text,
  sort int not null default 0,
  active boolean not null default true,
  created_at timestamptz not null default now()
);
create unique index if not exists item_variants_name on public.item_variants (lower(name));
alter table public.item_variants enable row level security;
drop policy if exists p_read on public.item_variants;
drop policy if exists p_write on public.item_variants;
create policy p_read on public.item_variants for select to authenticated using (true);
create policy p_write on public.item_variants for all to authenticated using (public.is_staff()) with check (public.is_staff());

alter table public.order_lines add column if not exists variant text;

-- does this product (group of Tally items) have brand variants?
create or replace function public.group_has_variants(p_grp text) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from item_variants v join items x on x.id = v.item_id
                  where v.active and public.item_group(x.name, x.unit) = p_grp)
$$;

-- the outlet shop: products as before, but a product with variants shows its variants instead
create or replace function public.my_shop()
returns table(id uuid, name text, category text, unit text, rate numeric, image_url text, sort_order integer, in_stock boolean, on_request boolean)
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
   where not public.group_has_variants(b.grp)
  union all
  select v.id, v.name, coalesce(v.category, i.category),
         coalesce(nullif(trim(i.outlet_unit), ''), i.unit),
         public.rate_for(i.id, public.my_party()),
         coalesce(v.image_url, i.image_url),
         coalesce(nullif(v.sort, 0), i.sort_order), true, i.on_request
    from item_variants v join items i on i.id = v.item_id
   where v.active and public.item_orderable(i) and public.my_party() is not null
     and (i.only_parties is null or public.my_party() = any(i.only_parties))
$$;

-- box sizes / Hindi names: the variants too
create or replace function public.item_extras()
returns table(product text, box_qty integer, name_hi text, pack_qty numeric, pack_name text)
language sql stable security definer set search_path = public as $$
  select public.item_group(i.name, i.unit), max(i.box_qty), max(nullif(trim(i.name_hi), '')),
         max(i.pack_qty), max(nullif(trim(i.pack_name), ''))
    from items i
   where public.item_orderable(i)
   group by public.item_group(i.name, i.unit)
  union all
  select public.item_group(v.name, ''), v.box_qty, nullif(trim(v.name_hi), ''), null::numeric, null::text
    from item_variants v join items i on i.id = v.item_id
   where v.active and public.item_orderable(i)
$$;

-- placing an order: a variant line is billed as its own Tally item and remembers the brand
create or replace function public.place_order(p_lines jsonb, p_note text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_party uuid := public.my_party();
  v_order uuid; v_no int; v_total numeric := 0; l jsonb; v_item uuid; q numeric; v_var text;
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
    select v.item_id, v.name into v_item, v_var
      from item_variants v join items i on i.id = v.item_id
     where v.id = (l->>'item_id')::uuid and v.active and public.item_orderable(i);
    if v_item is null then
      v_var := null;
      v_item := public.pick_item((l->>'item_id')::uuid, q);
    end if;
    if v_item is null then raise exception 'An item in the cart is no longer available'; end if;
    insert into order_lines (order_id, item_id, qty_ordered, qty, rate, variant)
      values (v_order, v_item, q, q, public.rate_for(v_item, v_party), v_var);
    v_item := null;
  end loop;
  if not exists (select 1 from order_lines where order_id = v_order) then raise exception 'Cart is empty'; end if;
  select coalesce(sum(amount), 0) into v_total from order_lines where order_id = v_order;
  update orders set total = v_total where id = v_order;
  return jsonb_build_object('id', v_order, 'order_no', v_no, 'total', v_total);
end $$;

-- "your regular products": count a variant order under the variant's name
create or replace function public.my_usual()
returns table(product text, times integer, last_at timestamptz)
language sql stable security definer set search_path = public as $$
  with hits as (
    select public.item_group(coalesce(l.variant, i.name), i.unit) as product, 'o' || o.id::text as k, o.placed_at as at
      from orders o
      join order_lines l on l.order_id = o.id
      join items i on i.id = l.item_id
     where o.party_id = public.my_party()
       and o.status not in ('rejected','cancelled')
       and coalesce(o.booking, false) = false
       and o.placed_at > now() - interval '90 days'
    union all
    select public.item_group(i.name, i.unit), 'b' || e.id::text, e.vch_date::timestamptz
      from (select id, vch_date, items, order_id from party_entries
             where party_id = public.my_party() and vch_date > current_date - 90
            union all
            select id, vch_date, items, order_id from party_entries_test
             where party_id = public.my_party() and vch_date > current_date - 90) e
      cross join lateral jsonb_array_elements(case when jsonb_typeof(e.items) = 'array' then e.items else '[]'::jsonb end) x
      join items i on lower(i.tally_name) = lower(x->>'name')
     where e.order_id is null
       and coalesce(x->>'charge', 'false') <> 'true'
  )
  select product, count(distinct k)::int as times, max(at) as last_at
    from hits
   where product <> ''
   group by product
$$;

-- splitting a line between two brands keeps the variant (and never merges two variants)
create or replace function public.split_line(p_line uuid, p_item uuid, p_qty numeric)
returns void language plpgsql security definer set search_path = public as $$
declare
  v_order uuid; v_status text; v_party uuid; v_item uuid; v_qty numeric; v_asked numeric; v_rate numeric;
  v_new_rate numeric; v_move_asked numeric; v_other uuid; v_seq bigint; v_var text;
begin
  if coalesce(public.my_role(), '') not in ('admin','store','helper') then raise exception 'Not allowed'; end if;
  select o.id, o.status, o.party_id, l.item_id, l.qty, l.qty_ordered, l.rate, l.seq, l.variant
    into v_order, v_status, v_party, v_item, v_qty, v_asked, v_rate, v_seq, v_var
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
  update order_lines
     set qty = qty - p_qty,
         qty_ordered = qty_ordered - v_move_asked,
         packed_qty = case when packed_qty is null then null
                           when packed_qty >= qty - p_qty then null else packed_qty end
   where id = p_line;
  select id into v_other from order_lines
   where order_id = v_order and item_id = p_item and id <> p_line and variant is not distinct from v_var limit 1;
  if v_other is not null then
    update order_lines set qty = qty + p_qty, qty_ordered = qty_ordered + v_move_asked, packed = false
     where id = v_other;
  else
    insert into order_lines (order_id, item_id, qty_ordered, qty, rate, seq, variant)
      values (v_order, p_item, v_move_asked, p_qty, v_new_rate, v_seq, v_var);
  end if;
  update orders set total = (select coalesce(sum(amount), 0) from order_lines where order_id = v_order)
   where id = v_order;
  if v_status <> 'placed' then perform public.refresh_order_invoices(v_order); end if;
end $$;

-- outlets' "Mere Orders": the variant name is in order_lines.variant (read with the line)
