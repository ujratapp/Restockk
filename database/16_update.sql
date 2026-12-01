-- Restockk update 16 (27 Nov 2026): outlet names + outlet units from Mohammed's sheets
-- Run in Supabase: SQL Editor -> paste ALL of this -> Run. Safe to run again.
-- Part A = update 15 (one product per name, change brand on an order, Push to invoice).
-- Part B = products with the SAME outlet name become ONE product (unit no longer has to match).
-- Part C = outlet names (269 products). "Ev. Snack Topping Sauce 4.5kg" kept separate.
-- Part D = "unit shown to outlets": one unit per joined product. Tally units and bills are NOT changed
--          (all joined units are 1 = 1, confirmed 27 Nov).

-- ================= Part A: update 15 =================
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


-- ================= Part B: group by name only =================
create or replace function public.item_group(p_name text, p_unit text)
returns text language sql immutable as $$
  select lower(regexp_replace(trim(coalesce(p_name, '')), '\s+', ' ', 'g'))
$$;

-- ================= Part C: outlet names =================
update public.items i set name = v.n, updated_at = now()
  from (values
  ('cfead2cf-9146-42f8-a8b1-904c6f7196a0', 'Tortilla'),
  ('ffc51b3d-e388-4c35-9674-8c96be9d211d', 'Tortilla'),
  ('564af427-88ce-411d-9257-ce83f11ce10f', 'Bun 4 Pcs'),
  ('c96d57db-f02d-4221-b29d-32d4f895fac2', 'Chocolate Premix'),
  ('408f0fa5-7137-4d89-b11b-00519850d718', 'Waffle premix'),
  ('2e605d83-9a57-44fb-9fd4-61607ccf9027', 'Donut premix'),
  ('da6f2f6f-36bd-4d9a-a158-0e51ebea0728', 'Red Velvet Premix'),
  ('723b8daf-f4db-4ce3-9c0e-c153f39afba4', 'Choco Muffin Premix'),
  ('3cc0c1b7-9db4-4b81-9e58-c976110d68b2', 'Tea time cake premix'),
  ('8a342c31-be09-4bab-baa0-0aab55634dee', 'Black Forest Premix'),
  ('6d67b1c4-d4ff-4691-a66c-88872de78d5f', 'Plum Cake Premix'),
  ('89a25120-5fb9-4b61-bc38-7f8d23500092', 'Donut premix'),
  ('b5358bc3-d783-4785-98fe-f4f719b0b15d', 'White Forest Premix'),
  ('bb0ceefc-0853-4210-849b-1120a1e02e17', 'DONUT mix'),
  ('eb922ff0-daba-4c3f-b814-79199309acd9', 'Dry fruit premix'),
  ('f846f844-e7c9-47b2-bbf5-7a25641c123e', 'Dry yeast'),
  ('c54f60da-5f64-418e-b094-26743b25e19f', 'Red Velvet Premix'),
  ('7893352b-4267-43ca-96cc-17ba90a2793e', 'Chocolate Premix'),
  ('75ba39bd-b515-48bd-bdda-5730cb51fc0a', 'Vanilla Premix'),
  ('509eb3be-888f-4f63-9549-625fa2561374', 'Pizza Base 6"'),
  ('7e8121b6-0e15-4c22-b2c3-d59be2de6724', 'Tortilla'),
  ('f98e8d63-f2c8-4573-8708-88ae7c27e0ca', 'Vanilla Premix'),
  ('ea112378-7da0-48e7-a266-097634d3e6f1', 'Chocolate Premix'),
  ('fd0ee967-7817-41a9-8f14-13ca267fe3bb', 'Vanilla Premix'),
  ('ebcf1567-3b6e-4b80-91ff-545949b3db2c', 'Red Velvet Premix'),
  ('1eb0844b-e813-4e48-a1b1-397d7ca1db98', 'Chocolate Premix'),
  ('07ebf8fd-2059-4c1d-a774-af88d1f3720f', 'Vanilla Premix'),
  ('cc7e8ae0-db99-4d0e-8c0a-220122432540', 'Dark Chocolate'),
  ('9f5ad67b-afe6-4745-94a1-ef234715986f', 'White Chocolate'),
  ('a1c23317-00d9-41c6-b4f0-faef493ed919', 'Chocolate Premix'),
  ('cd6933c4-737e-4b3f-9184-6a7e5fc3e59a', 'Vanilla Premix'),
  ('d31e7ab1-9203-4ccc-90db-fcf8ea979975', 'Red Velvet Premix'),
  ('3765b873-d53c-4d59-b2a7-12e0b88fb0f1', 'Bun 4"'),
  ('022acd24-fe10-4831-951b-6781b931d449', 'Bun 4"'),
  ('e2954588-3593-40fa-a0ca-3467cf749d55', 'Bun American 5"'),
  ('6256b8ca-630b-40a3-a9e9-9f2465416ee5', 'Pizza base 6"'),
  ('20168d63-b567-4431-b208-b671497b50ba', 'Pizza base 8"'),
  ('818c42fb-6f6d-407c-8e09-43cd3524c52d', 'Mixed Drumsticks'),
  ('844e15cf-6bd4-46f0-9b8a-4fd31f4f1789', 'Mixed Chicken Strips'),
  ('eb38d590-4c3c-4e79-b392-8f7465951225', 'Mixed Elfam Drumsticks'),
  ('a18c547d-0806-4628-80af-a7de114a2e73', 'Mixed Elfam full chicken'),
  ('d20e731d-ec74-4306-9d1f-be7ea6e103b9', 'Mixed full Chicken'),
  ('99f87294-d4c0-4e37-879e-01cfe7b7cb9a', 'Mixed Powergrill'),
  ('8b6a9594-7d5a-4dfc-88cc-28fe4797948d', 'Boneless chicken (Kachha)'),
  ('78f20a68-a08e-433c-9a4c-f60d2003df89', 'Leg Piece (Kachha)'),
  ('4208df81-8213-43af-9dcb-94d4e15cfb7b', 'Besan'),
  ('c78958e2-1bd1-4c7a-a0e8-9df3e88aecc2', 'Bread Improver'),
  ('6afbefba-f8b2-4f62-9efb-b7e6a4da0bc6', 'Maida'),
  ('72684435-6457-4646-a12a-e066f9ba5ace', 'Palm Oil'),
  ('6fa4d9ba-332d-43f0-a871-dca8cd1f6698', 'Palm Oil'),
  ('b5569ed3-64fb-474f-9c57-d609965b2a17', 'Pizza improver'),
  ('262b3d81-8268-47c1-b5ae-92ffa376b24d', 'Sunflower oil'),
  ('2e93bf84-c0e1-4eef-9e58-1e5dffe781bc', 'Alloo Tikki'),
  ('88552ff3-46b0-465d-9424-e8bf3f949343', 'Butter'),
  ('41012b25-83b8-4405-8d50-2e75ed9c2ada', 'Butter'),
  ('f498dd2e-bb13-45bb-ad79-d8b4a131fc32', 'Cheese Filler'),
  ('ed4fb023-99c5-4520-a3c3-df7ec1e5ad58', 'Cheese Slice'),
  ('b58771d9-3018-471b-8747-fd4821c40e54', 'Cheese Slice'),
  ('90fdff67-e43b-4e50-9332-7c7440475cd0', 'Cheese Slice'),
  ('0a70b062-fe7d-44a3-aa2b-1f76aa07a8c9', 'Chilly garlic potato pops'),
  ('e0d81de9-2607-432b-ad14-f61e594457e6', 'Cheese Filler'),
  ('544f2dba-45ee-4498-99b2-c6d6111dbe33', 'French Fries'),
  ('b93a79e1-6eb3-49ca-a4af-8a3581d5f86c', 'Lebanese Kebab'),
  ('0cb473a3-20a8-42fd-ae7f-b5a47b5e107a', 'Masala Fries'),
  ('f9d7fdec-e0dd-4e69-a849-f68b2a4bf928', 'Masala Fries'),
  ('0b784bda-5f6a-4727-92ab-f98f31f62a93', 'Ghee'),
  ('d01c68e6-b587-4967-8909-4d9a453a78a7', 'Paneer'),
  ('9e2f3e18-a19c-48e0-98b1-eb1545681f43', 'Pizza Cheese'),
  ('2d8695e8-a877-4c2c-888f-340fe1c5a8dc', 'Pizza Cheese'),
  ('5a8d5dab-28c7-4a05-bd2f-4f898a7771d9', 'Pizza Cheese'),
  ('cd7cd5b8-1918-41ae-a953-59470df180f9', 'Paneer'),
  ('89f23e92-f733-4f39-a226-88e9bf9daea3', 'Pita Bread'),
  ('18700809-b6b3-4969-ba26-deabc3b06b96', 'Pita Bread'),
  ('1647d7cb-b384-42b2-9657-6ea1cf511f61', 'Jumbo Burger Patty'),
  ('dfc25046-70a0-4ee8-86ab-954a97bf7a0b', 'Turken Kebab'),
  ('364c6310-25c0-47fa-b3bd-55c13dd7857e', 'Veg Fingers'),
  ('218a7e15-7066-4e34-9b89-f8d497c8f66e', 'Veg nuggets'),
  ('a2f4ab09-4c3d-46b1-9114-130c279d31f6', 'Chicken Patty'),
  ('ba9d9c52-8cf7-4bfc-84ff-59cf8fc72b23', 'Chicken Patty'),
  ('3ac794d5-d8a1-45d2-b550-e3e1d749a8eb', 'Delight Burger Patty'),
  ('f3a6317a-2ff8-48a8-a46d-16f28693fdca', 'Jumbo Burger Patty'),
  ('0ae09e7c-0ae7-4f5e-b53d-731e580686d5', 'Delight Burger Patty'),
  ('9798a517-dc0f-4ee3-8b25-bed82b721a8f', 'Delight Burger Patty'),
  ('8c45be50-d8b3-47b4-994c-e65e5fdd1594', 'Jumbo Burger Patty'),
  ('b24d0bd7-8996-4ba2-9620-0c6b5d638cc0', 'Delight Burger Patty'),
  ('db771108-9ba9-4721-98d5-ba771d805baf', 'Veg Fingers'),
  ('997fc3b3-7945-4f9e-ba1a-825b7766242f', 'Veg Fingers'),
  ('9e6f96fe-a0de-456a-b400-bcc7fa4ae54b', 'Grill Oven for Elfam'),
  ('9e15ab71-706a-4621-8e81-903caa49a584', 'Breading Basket'),
  ('63280317-1fd2-4be3-8a83-17a4b737a607', 'Breading Table'),
  ('a4fcd4f8-d8a8-4ebf-b00f-443a485e9fa8', 'Clip on'),
  ('6a2ab0b0-79db-4614-866e-217163021e6c', 'Timer'),
  ('f8849b35-9078-4d8f-8562-08952f6d37ce', 'Electric Fryer'),
  ('a3148125-854b-4e4e-8392-ff4c7125dc14', 'Electric Fryer Jali'),
  ('41760f9c-0c5d-4531-9c2e-cfa99cf61070', 'Fryer Assembly'),
  ('9ff2a31b-957c-4181-8153-4ca34baab3da', 'Gas Fryer'),
  ('29b687f9-c5d1-4f80-bf4b-8a32dfcbb702', 'Gridle'),
  ('c2acc84b-5d14-46bf-840b-254bef28fc8d', 'Cash Drawer'),
  ('91a42707-4f47-4b86-a879-123fe14ffaf9', 'POS System'),
  ('b4e9a77e-a6d0-4d46-bd1c-7de4d4a2dd13', 'Marinator'),
  ('19a328f4-0294-4d69-a77c-700222e04d06', 'Pizza oven'),
  ('b1f9f9cd-27ec-43e7-a61a-6c16e2f6b4f6', 'POS System'),
  ('5af03083-beea-499d-aca3-739b4dca6b3e', 'POS System'),
  ('d35f89d0-eef1-4f32-91bb-38f6cb7acf71', 'Thermal Printer'),
  ('4b34d457-2d4a-487c-94ba-32b3cc5a1ca7', 'Thermal Printer'),
  ('394cb8fe-716f-49d8-8aa6-e424e223a509', 'Griller'),
  ('ffb692e3-e830-4fa4-b058-75404c020f40', 'Thermostate'),
  ('94647190-2693-40fb-9969-6e89f4d171ff', 'Working Table'),
  ('339eb021-1508-4d24-9900-855d70cc939c', 'Air freshener'),
  ('4e291ea1-b75e-49c6-8014-19efff8709e6', 'Bar one'),
  ('36f55186-556e-4f4f-93e9-a1bcd7de50a8', 'Black olive tin'),
  ('def617b4-085f-4838-ae9d-eb94eef4a1b6', 'Black olive bottle'),
  ('1c17281d-ad82-413d-8f49-1c7df9a67e7d', 'Jalepeno'),
  ('5857ff61-3893-4d0c-a240-ede74c8c7877', 'Petpooja software'),
  ('0c06ccfa-bc8f-4d60-8280-041575ff2353', 'Printing plate'),
  ('81d004f0-c21d-4a8e-9a3c-7cf7a45b6188', 'Red paprika'),
  ('b6d68e20-24c8-4009-b001-9584c5ea8862', 'Tea irani pkt'),
  ('2df6cfb3-9975-4908-bd02-ea5672a8546e', 'Tea powder pkt'),
  ('256d839f-2f55-4f3c-b3e1-b9ab6cab0ed0', 'Aluminium Foil'),
  ('40573309-2b6f-475b-b272-7514b8c2590d', 'Bucket and lid'),
  ('b1929774-df4c-4cc8-945c-20eaf3d5c2d8', 'Butter paper'),
  ('cc58ed63-b3b6-4af5-af3f-3ce8349a806a', 'Cap'),
  ('48fdb692-e689-4291-b6ac-7afdcc8d26fc', 'Carry Bag Large'),
  ('d40e70c5-eac4-4f96-9537-325324895ad8', 'Carry Bag Medium'),
  ('48fca6e2-4faf-4d05-90d3-87370d0c11e7', 'Carry Bag Pizza'),
  ('2107cf40-7a36-4495-a451-a99458e380d0', 'Carry Bag Small'),
  ('3e8e5381-da95-47d0-9012-572b20f29adb', 'Cello tape'),
  ('7e6ae0d1-1e1e-47ba-9f76-c9d848e3c1a8', 'Dip Packing'),
  ('a0f4657e-4ecb-4843-8448-8dc2103f5031', 'Disosable Glass'),
  ('5ccab04d-a535-4848-8424-167b179accf9', 'Elfam Boxes'),
  ('b1ae0f8a-cd6f-4ae8-8707-2f957d1db74f', 'Garbag Bag'),
  ('5f7a6a8e-ddbe-4f90-960e-69c701b78d54', 'Gloves'),
  ('1a42bb37-c99a-4bc0-a887-ccbab7bca338', 'Butter paper'),
  ('a9db406d-2822-4c45-bfd3-30ae4dede9e9', 'Printer Roll 80mm'),
  ('57a6c3b9-3f9a-4aaf-ae62-b24d695bdaf7', 'Packing Box Large'),
  ('f05ee4ba-cc87-446d-84b5-464bfb219ab3', 'Packing Box Small'),
  ('af89deaf-f86a-4f87-82e0-c13bdca0efaa', 'Packing Plastic'),
  ('4732fcad-690a-4b2b-9015-d536a119ead2', 'Paper Plate'),
  ('4d40fccc-c5fc-4754-a030-c237ab8ac645', 'Paper Roll Small'),
  ('72a70ef0-2a04-4514-9c31-e639b264dbb9', 'Pizza Box small'),
  ('3b0b4765-0345-4dd6-9d6a-dc9bb4ad94be', 'Pizza Box 12"'),
  ('34ba20bc-6cef-478f-96d4-83b131d85d7c', 'Shake Glass'),
  ('42bac3bc-fb00-4cf5-87ce-003a390a70bf', 'Tissue paper'),
  ('089d0f52-e9d5-40f5-9a93-cd092074267d', 'Wrap cover'),
  ('f701fa2e-2c65-444d-9fd4-38fb1390a3c0', 'Bucket and lid'),
  ('c5bbcfb4-be41-4deb-bd53-a060762683e5', 'Clip On A1 Size'),
  ('a6721a2e-df5a-4441-9cbe-28c6b69c287c', 'Clip On A2 Size'),
  ('60fa1412-5836-4a4e-9784-1f2c72cad2a1', 'Lollypop Board'),
  ('0e739c6f-845a-4796-91b4-bc192c7d5c37', 'Clip On A2 Size'),
  ('3e489694-ba74-40b4-9ea1-bfb1d8b93d98', 'Clip On A1 Size'),
  ('dbe3d93d-4682-4b39-b696-58ad0a098f63', 'Clip On A2 Size'),
  ('dfff2fb0-7c56-49ca-947a-5651f2b2d6de', 'Glass Writing Board'),
  ('c40aa1c9-da3c-46d8-9af1-0fc460a1c8f3', 'Cheese Chilli'),
  ('f7c19ec5-cd74-4761-a0f2-32c1ffd78c67', 'Chilli garlic'),
  ('ff0abfa8-24bf-4fc4-b3ac-0194dda54837', 'Ketchup Sachete 8gm'),
  ('6fbeb401-e405-4a68-a13c-8e4101159cc2', 'Mayonaise'),
  ('b9796aaa-4ad7-4a3d-86ea-b76584deef99', 'Cheese Blend'),
  ('d4d21f90-fda6-4363-926b-ad22afbd11ec', 'Cheese Blend'),
  ('0aff99b1-48eb-4b21-9aa3-82a2772a3c87', 'Chilli garlic'),
  ('a4439abf-37e2-4321-a304-6127a400c0dc', 'Chilli garlic'),
  ('8fce1ca8-be4d-48e7-a719-185d61e9e5aa', 'Green Chilli Sauce'),
  ('31735269-3206-4efe-9493-b8915eccc9c3', 'Ketchup Sachete 8gm'),
  ('fbb0b827-d222-4ce7-81fd-379d30c208e1', 'Ketchup Sachete 8gm'),
  ('c635d466-ca84-4700-9831-6153ff345336', 'Red Chilli Sauce'),
  ('450e99f4-166e-40c7-91a7-aba6e7136019', 'Tandoori Sauce'),
  ('9b0b239f-3613-4a0b-8488-b5946f53a680', 'Tandoori Sauce'),
  ('ef19dd8e-51c0-4341-8c9d-372efa141a79', 'Thousand Island'),
  ('ce914850-30d5-4a9a-b353-92e2ef05aad5', 'Ketchup 1.18 kg Pouch'),
  ('374b3328-1b1c-4184-9bf5-aeef50a817c1', 'Mayonaise'),
  ('541d1f05-16fa-469f-b00f-2a97b2f0c288', 'Pizza Topping'),
  ('f5fc6854-a3cc-43e2-bee2-924ddfc71bc2', 'Pizza Topping'),
  ('0e19d23e-b02d-4b0c-9a13-be5172ba2432', 'Snack Topping 4.5kg'),
  ('d34e9b51-d1fa-4fa6-96e1-b69720d35358', 'Ketchup 1.18 kg Pouch'),
  ('1c8e6a72-c889-4a0f-a1dc-f658095b4a94', 'Vinegar'),
  ('cf4b65ce-2894-442f-bad8-224a218d7ed0', 'Mayonaise'),
  ('8b1868fb-8679-4b31-85a0-607b69cfb5dd', 'Salsa maxicana'),
  ('5a375761-0402-441d-af32-e1975c4f60aa', 'Salsa maxicana'),
  ('6156128c-733f-4acb-98c4-6dca0365cbc9', 'Cheese Chilli'),
  ('b01a35a8-cf6d-472b-b1dc-897df6c7699d', 'Cheese Chilli'),
  ('f936f69c-6273-481f-89e3-1ad09af8a8a4', 'Green Chilli Sauce'),
  ('47419a8b-2646-4ca4-8758-743434fc12ec', 'Red Chilli Sauce'),
  ('8dc84e6f-cc88-4181-a1dd-13ef4771d18b', 'Salsa maxicana'),
  ('924d3e24-6f3a-4144-92b7-cd938d98dbe8', 'Cheese Dressing'),
  ('3ab57441-03d2-43c4-a777-07197fc151cb', 'Green Chilli Sauce'),
  ('39760e9c-8e21-46ff-8b50-68f54fda78f9', 'Red Chilli Sauce'),
  ('cb87ca2c-1f28-42d1-8f7c-1610122f1255', 'Soya Sauce'),
  ('a0bca4b0-6057-47ff-9cac-cc639de27661', 'Vinegar'),
  ('c5c3452c-e8d5-48c6-9a4c-0053cfe18837', 'Cheese Dressing'),
  ('efeb3ab1-d7e2-4dfa-aaaa-951fe7b32cbf', 'Black Current'),
  ('cf08d3a6-b9dc-46c0-8494-620bc81549c4', 'Blue Berry Crush'),
  ('9806d9b7-d4dd-4084-a11c-f6e2e399af03', 'Chocolate Syrup'),
  ('00bb4c81-1a8d-4b23-9a2c-3e9bbf7d272d', 'Chocolate Syrup'),
  ('38e04b6b-dc3d-4a24-a898-efc05b742944', 'Chocolate Syrup'),
  ('300c1985-8168-427b-b637-40fd25578a2e', 'Milk Cream'),
  ('17104680-f79b-4ba1-9f3e-2640b5f0a94d', 'Hazelnut Crush'),
  ('ac4f7bd6-e60c-4a0c-a8b6-07a5358c3fc5', 'Shake Powder'),
  ('55617cce-1669-4499-92be-f5b3d0ac59a5', 'Mango Crush'),
  ('bd68e8c6-e208-4a76-80f5-4f045d40f20f', 'Mango Crush 5liter'),
  ('d768aece-4937-47f5-9f9c-b751fc061f49', 'Milk'),
  ('fbc943ff-cbc8-45f0-a26e-f7a89e7b0f5e', 'Milk Cream'),
  ('8246b2d2-1fe3-4ed1-8751-822ed3862f7e', 'Milk Cream'),
  ('e4516a56-4b87-4707-b8cc-d82b784c2b55', 'Orange Crush'),
  ('41d42649-458c-4c5e-988b-c71835c3fd9b', 'Orange Crush 5 Liter'),
  ('c68864a0-f5fe-46e3-bb21-ea7d0e33ea61', 'Strawberry Crush'),
  ('ee68129d-fe76-47eb-9a46-bc6c7bfc2462', 'Strawberry Crush 5Liter'),
  ('d8034535-953c-4fe8-8167-46e7d2228df7', 'Strawberry Crush'),
  ('a65dee55-858f-4ebb-bc72-3c9d8f6625c5', 'Cold drink 1 Liter'),
  ('7cc88468-a42e-4ce2-ba5e-db4f13cc9ff5', 'Coca cola 1 ltr'),
  ('7dbab744-7519-4e34-8965-16e40fca9ade', 'Coca Cola Can'),
  ('99c9c911-ffbb-4c76-9ad5-6af3e76d4108', 'Coca Cola Can'),
  ('87095c23-4ee5-453a-81f1-dc9a53a3101b', 'Pepsi 750ml'),
  ('d9a327b8-18d7-497d-b4d7-ef30866fc9af', 'Thumbs Up 750ml'),
  ('448b1595-574e-454b-b1a0-2025fe63c637', 'Coca Cola Premix'),
  ('d18a29d5-d573-4e72-a1ed-96efd8e6d7ef', 'Mojo reo drink'),
  ('db0f8610-a945-4af9-af8e-dd9f7e9e45e0', 'Supreme water'),
  ('847f751b-0ff9-444e-80ec-dd6d617a40bb', 'Water Bottle'),
  ('64b5aa77-8a12-4049-b319-4a8d1c71cdba', 'Blazing spice'),
  ('e2582854-395c-4429-8316-ed39e90971f2', 'Chilli Flex Bulk'),
  ('f678c94a-96ec-4c8a-8bd2-40cb4231bfd8', 'Chilli Flex Sachete'),
  ('413f9bd0-d3cf-4ed4-8d32-8cca1429fa8d', 'Chipotle spice'),
  ('b80aee1e-267b-4f0f-a332-0ad316c7e5f7', 'Chilli Fleks Sachete'),
  ('7545b159-10c3-4a64-8188-631d2446a166', 'Chilli Flex Bulk'),
  ('41edc820-d716-4868-8c08-d715db378dba', 'Oregano Sachete'),
  ('764ac005-7867-42f4-85f8-8e01e1c72320', 'Oregano Sachete'),
  ('baa3bcc5-579b-4777-b6ee-8bb0af68f4fc', 'Oregano Sachete'),
  ('6a161601-6d75-490f-b549-5d4bf4602bfc', 'Oregano Bulk'),
  ('0a62421d-697e-41b3-9f0a-55b50931ce07', 'Oregano Sachete'),
  ('20f2b28a-0ad3-4de8-a97e-7d05b756f333', 'Chilli Flex Sachete'),
  ('86dbb7b9-e008-49cf-ade2-a9fb371fa3a7', 'Paneer shawarma peppery'),
  ('5df43208-3c90-4ee1-a409-6c28047f436f', 'Shawarma spice'),
  ('17dc194c-9a92-43e3-a0b4-4f9cf7d3760c', 'Spice for marination'),
  ('b7e47ac8-0d0b-41c9-a8f9-bfa1c59e0799', 'Aluminium Tray'),
  ('237f4de0-67a3-40ce-8e1e-84ba05017f95', 'Belan for Pizza'),
  ('6fb7e52d-c3f0-48bb-b502-7b5baf954119', 'Bread Knife'),
  ('73d52fa3-3bde-49f1-8dc4-0e6815e06ef4', 'Cutting Knife'),
  ('f5ec7538-baf3-4dfc-a7d6-bfe66eef7836', 'Cutting Knife'),
  ('22bec20a-f2f4-427b-b0e3-f5dac116533a', 'Cutting Knife'),
  ('509f4931-0f02-4343-86a5-07a9e7b7dd0e', 'Chopping board'),
  ('e76e16b5-2760-410b-88e9-17ff18b12ee3', 'KOT Holder'),
  ('13ebf43c-43c3-41dc-acaf-e16e1e30eb6e', 'Paper roll'),
  ('834afe72-0a38-46f5-8912-2c19573d96f5', 'Pizza screen 10"'),
  ('3d5ada2e-18be-4398-8613-3c80ee690f31', 'Pizza screen 8"'),
  ('49f39542-935c-4ed3-aac9-7a29c021a0db', 'Pizza cutter'),
  ('7883f30b-9a8e-470b-8564-4eb5c25c0e3a', 'Pizza cutter'),
  ('ce06996e-3f78-4520-8514-844b06dbc8a2', 'Pizza Lifter'),
  ('c47e078e-826d-44af-8560-b952f5cc54b5', 'Pizza Lifter'),
  ('2cf03c3d-4eb0-41fd-9084-14959be8e3c3', 'Pizza pan'),
  ('de067d25-5690-4080-b559-1bb20eee3212', 'Pizza pan'),
  ('d6aa66b2-b5a5-4dcb-b3e9-ca2fa8299499', 'Pizza pan'),
  ('1fd7a981-42f9-4ac2-8e1e-8c6f6898db95', 'Pizza ring'),
  ('faf6b1a6-558f-4d29-8faa-8057e59388b2', 'Pizza screen 12"'),
  ('7dec1c88-8f2d-4ba3-9f38-aab615531ebe', 'Pizza screen 6"'),
  ('153f74e7-6dd8-4607-a31a-8b7335a768a6', 'Platter tray'),
  ('84b0fcd0-5473-4c34-bbcf-8bb0fbb58267', 'Platter tray'),
  ('99ec87aa-c52c-43d0-b41a-9c3afd21a5f3', 'Profile Light 8 Feet'),
  ('4b7bd412-1aa3-4612-882c-3e39e6aded13', 'Pizza ring 12"'),
  ('7ba72348-9516-4901-ba66-60d847509687', 'Pizza ring 6"'),
  ('d73d2dcc-bebe-4a99-ac3c-b3ed18df711d', 'Pizza ring 8"'),
  ('3eb303af-0342-4fd3-bd7d-769ee0bc827e', 'Snacks plate'),
  ('d9d29f85-31ee-4f38-8314-79d58d9f8099', 'Tray Medium'),
  ('a0ab9a47-7f74-4a47-b543-7f02b0fd43d6', 'Tray Medium Green'),
  ('c5ac57f4-1a41-49b4-bd75-04da617a5787', 'Tray Medium Red'),
  ('d8fc78ca-809d-47ee-a24b-2973392dbc59', 'Tray Medium Red'),
  ('2a48404b-4bc6-47a0-9154-dcb7a0e9d9b5', 'Tray Large Green'),
  ('8d77394b-cc27-414a-b020-2724b3683b7d', 'Tray Large Red'),
  ('4e892e53-6e03-45ae-8433-91527454e6e0', 'Tray Small Red'),
  ('c0cf190f-5287-42c7-84f6-0faa1829986a', 'Tray Small Black'),
  ('edb85eab-b9e2-4ad3-baa6-dcfe4a8dbb32', 'Tray Small Red'),
  ('fdb8d580-d011-46a7-b1eb-fdc2283fa86e', 'Wooden spatula')
  ) as v(id, n)
 where i.id = v.id::uuid and i.name is distinct from v.n;

-- ================= Part D: unit shown to outlets =================
alter table public.items add column if not exists outlet_unit text;   -- empty = use the Tally unit

update public.items i set outlet_unit = v.u, updated_at = now()
  from (values
  ('cfead2cf-9146-42f8-a8b1-904c6f7196a0', 'Pkt'),
  ('ffc51b3d-e388-4c35-9674-8c96be9d211d', 'Pkt'),
  ('7e8121b6-0e15-4c22-b2c3-d59be2de6724', 'Pkt'),
  ('72684435-6457-4646-a12a-e066f9ba5ace', 'Box'),
  ('6fa4d9ba-332d-43f0-a871-dca8cd1f6698', 'Box'),
  ('f498dd2e-bb13-45bb-ad79-d8b4a131fc32', 'pc'),
  ('ed4fb023-99c5-4520-a3c3-df7ec1e5ad58', 'Pkt'),
  ('b58771d9-3018-471b-8747-fd4821c40e54', 'Pkt'),
  ('90fdff67-e43b-4e50-9332-7c7440475cd0', 'Pkt'),
  ('e0d81de9-2607-432b-ad14-f61e594457e6', 'pc'),
  ('91a42707-4f47-4b86-a879-123fe14ffaf9', 'pc'),
  ('b1f9f9cd-27ec-43e7-a61a-6c16e2f6b4f6', 'pc'),
  ('5af03083-beea-499d-aca3-739b4dca6b3e', 'pc'),
  ('40573309-2b6f-475b-b272-7514b8c2590d', 'pc'),
  ('f701fa2e-2c65-444d-9fd4-38fb1390a3c0', 'pc'),
  ('c40aa1c9-da3c-46d8-9af1-0fc460a1c8f3', 'pc'),
  ('f7c19ec5-cd74-4761-a0f2-32c1ffd78c67', 'Pkt'),
  ('0aff99b1-48eb-4b21-9aa3-82a2772a3c87', 'Pkt'),
  ('a4439abf-37e2-4321-a304-6127a400c0dc', 'Pkt'),
  ('ce914850-30d5-4a9a-b353-92e2ef05aad5', 'pc'),
  ('541d1f05-16fa-469f-b00f-2a97b2f0c288', 'Pkt'),
  ('f5fc6854-a3cc-43e2-bee2-924ddfc71bc2', 'Pkt'),
  ('d34e9b51-d1fa-4fa6-96e1-b69720d35358', 'pc'),
  ('6156128c-733f-4acb-98c4-6dca0365cbc9', 'pc'),
  ('b01a35a8-cf6d-472b-b1dc-897df6c7699d', 'pc'),
  ('9806d9b7-d4dd-4084-a11c-f6e2e399af03', 'pc'),
  ('00bb4c81-1a8d-4b23-9a2c-3e9bbf7d272d', 'pc'),
  ('38e04b6b-dc3d-4a24-a898-efc05b742944', 'pc'),
  ('300c1985-8168-427b-b637-40fd25578a2e', 'pc'),
  ('fbc943ff-cbc8-45f0-a26e-f7a89e7b0f5e', 'pc'),
  ('8246b2d2-1fe3-4ed1-8751-822ed3862f7e', 'pc'),
  ('153f74e7-6dd8-4607-a31a-8b7335a768a6', 'pc'),
  ('84b0fcd0-5473-4c34-bbcf-8bb0fbb58267', 'pc'),
  ('c5ac57f4-1a41-49b4-bd75-04da617a5787', 'pc'),
  ('d8fc78ca-809d-47ee-a24b-2973392dbc59', 'pc'),
  ('4e892e53-6e03-45ae-8433-91527454e6e0', 'pc'),
  ('edb85eab-b9e2-4ad3-baa6-dcfe4a8dbb32', 'pc')
  ) as v(id, u)
 where i.id = v.id::uuid and i.outlet_unit is distinct from v.u;

-- the shop shows the outlet unit (if set) instead of the Tally unit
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
           order by public.item_group(i.name, i.unit), i.stock_qty desc, i.id) b
$$;
revoke all on function public.my_shop() from public, anon;
grant execute on function public.my_shop() to authenticated;

-- check: should show update15 = 1 and about 187 outlet products
select (select count(*) from pg_proc where proname = 'tally_push_invoices') as update15,
       count(distinct public.item_group(name, unit)) as outlet_products
  from public.items where visible;
