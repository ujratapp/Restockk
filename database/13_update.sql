-- Restockk update 13: New outlet opening goods (checklist -> one approved order), new outlets from the app

-- outlet details used when the app creates the ledger in Tally
alter table public.parties add column if not exists state text;
alter table public.parties add column if not exists gstin text;
alter table public.orders add column if not exists opening boolean not null default false;

-- the opening checklist (owner/manager can change it later)
create table if not exists public.kit_lines (
  id uuid primary key default gen_random_uuid(),
  section text not null,
  name text not null,
  sort int not null default 0,
  patterns text[] not null default '{}',   -- store item names that belong to this line (ilike patterns)
  item_ids uuid[] not null default '{}',   -- extra items picked by hand
  active boolean not null default true
);
alter table public.kit_lines enable row level security;
drop policy if exists "rk staff kit_lines" on public.kit_lines;
create policy "rk staff kit_lines" on public.kit_lines for all to authenticated
  using (public.is_staff()) with check (public.is_staff());

-- one checklist being filled for one new outlet (saved as a draft until the order is made)
create table if not exists public.opening_kits (
  id uuid primary key default gen_random_uuid(),
  party_id uuid references public.parties(id) on delete set null,
  status text not null default 'draft' check (status in ('draft','ordered')),
  data jsonb not null default '{}',
  order_id uuid references public.orders(id) on delete set null,
  created_by text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
alter table public.opening_kits enable row level security;
drop policy if exists "rk staff opening_kits" on public.opening_kits;
create policy "rk staff opening_kits" on public.opening_kits for all to authenticated
  using (public.is_staff()) with check (public.is_staff());

-- checklist with the store items of each line (stock right now)
create or replace function public.kit_catalog()
returns jsonb language sql stable security definer set search_path = public as $$
  select case when not public.is_staff() then '[]'::jsonb else coalesce(jsonb_agg(x order by x->>'sort_key'), '[]'::jsonb) end
  from (
    select jsonb_build_object(
      'sort_key', lpad(k.sort::text, 6, '0'),
      'id', k.id, 'section', k.section, 'name', k.name, 'sort', k.sort,
      'patterns', to_jsonb(k.patterns), 'item_ids', to_jsonb(k.item_ids),
      'items', coalesce((
        select jsonb_agg(jsonb_build_object(
                 'id', i.id, 'name', i.name, 'firm', f.name, 'unit', i.unit, 'rate', i.rate,
                 'stock', i.stock_qty, 'on_request', i.on_request, 'category', i.category,
                 'machine', lower(coalesce(i.category, '')) like 'machine%',
                 'image_url', i.image_url)
               order by (i.stock_qty > 0) desc, i.name)
          from items i join firms f on f.id = i.firm_id
         where i.visible
           and (regexp_replace(i.name, '\s+', ' ', 'g') ilike any (k.patterns) or i.id = any (k.item_ids))
      ), '[]'::jsonb)) as x
    from kit_lines k where k.active
  ) t
$$;
revoke all on function public.kit_catalog() from public, anon;
grant execute on function public.kit_catalog() to authenticated;

-- makes one APPROVED order from the checklist (challan, Tally bill and packing follow as usual)
create or replace function public.kit_place_order(p_kit uuid, p_party uuid, p_lines jsonb, p_note text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_order uuid; v_no int; l jsonb; q numeric; r numeric; it record; v_total numeric;
begin
  if not public.is_staff() then raise exception 'Only the store can do this'; end if;
  if not exists (select 1 from parties where id = p_party) then raise exception 'Choose the outlet'; end if;
  if jsonb_array_length(coalesce(p_lines, '[]')) = 0 then raise exception 'Enter at least one quantity'; end if;
  insert into orders (party_id, note, opening)
    values (p_party, concat_ws(E'\n', 'NEW OUTLET OPENING GOODS', nullif(trim(p_note), '')), true)
    returning id, order_no into v_order, v_no;
  for l in select * from jsonb_array_elements(p_lines) loop
    q := (l->>'qty')::numeric;
    if q is null or q <= 0 then continue; end if;
    select id into it from items where id = (l->>'item_id')::uuid;
    if not found then raise exception 'An item was not found'; end if;
    r := nullif((l->>'rate')::numeric, 0);
    insert into order_lines (order_id, item_id, qty_ordered, qty, rate)
      values (v_order, it.id, q, q, coalesce(r, public.rate_for(it.id, p_party)));
  end loop;
  if not exists (select 1 from order_lines where order_id = v_order) then raise exception 'Enter at least one quantity'; end if;
  update orders set booking = false where id = v_order;   -- opening goods: not a prepaid booking
  perform public.approve_order(v_order, '[]'::jsonb, null);
  select total into v_total from orders where id = v_order;
  if p_kit is not null then
    update opening_kits set status = 'ordered', order_id = v_order, party_id = p_party, updated_at = now()
     where id = p_kit;
  end if;
  return jsonb_build_object('id', v_order, 'order_no', v_no, 'total', v_total);
end $$;
revoke all on function public.kit_place_order(uuid, uuid, jsonb, text) from public, anon;
grant execute on function public.kit_place_order(uuid, uuid, jsonb, text) to authenticated;

-- the checklist lines (only the first time)
do $$ begin
if not exists (select 1 from public.kit_lines) then
insert into public.kit_lines (section, name, sort, patterns) values
  ('Machines & Equipments', 'Assembly for Fryer (Reduced Diaphragm)', 10, array['%fryer assembly%']::text[]),
  ('Machines & Equipments', 'Breading Table with Bucket + Net', 20, array['%breading table%']::text[]),
  ('Machines & Equipments', 'Deep Fat Fryer Dean SR42G', 30, array['%gas fryer%']::text[]),
  ('Machines & Equipments', 'Deep Fridge 500 Ltr', 40, '{}'::text[]),
  ('Machines & Equipments', 'Electric Fryer Dual Chamber', 50, array['%electric fryer%']::text[]),
  ('Machines & Equipments', 'Exhaust Fan System Commercial', 60, '{}'::text[]),
  ('Machines & Equipments', 'Griddle Dual Surface', 70, array['%gridle%','%griddle%']::text[]),
  ('Machines & Equipments', 'Kitchen Timer', 80, array['%kitchen timer%']::text[]),
  ('Machines & Equipments', 'LPG Cylinder Commercial', 90, '{}'::text[]),
  ('Machines & Equipments', 'Mixer Grinder Sujata', 100, '{}'::text[]),
  ('Machines & Equipments', 'Pizza Oven', 110, array['%pizza oven%']::text[]),
  ('Machines & Equipments', 'POS System ReLPOS155+ Hitech', 120, array['%pos system%','%cash drawer%']::text[]),
  ('Machines & Equipments', 'Wrapstick Software + Thermal Printer x2 (78mm)', 130, array['%thermal printer%','%petpooja%']::text[]),
  ('Machines & Equipments', 'Preparation Table', 140, '{}'::text[]),
  ('Machines & Equipments', 'Refrigerator', 150, '{}'::text[]),
  ('Machines & Equipments', 'Sandwich Griller Dual Grill', 160, array['%sandwich griller%']::text[]),
  ('Machines & Equipments', 'Shake Machine (Thick Shake)', 170, '{}'::text[]),
  ('Machines & Equipments', 'Shawarma Machine Automatic Rotary', 180, '{}'::text[]),
  ('Machines & Equipments', 'Sink with Side Bar for Cutting', 190, '{}'::text[]),
  ('Machines & Equipments', 'Ticket Holder', 200, array['%kot holder%']::text[]),
  ('Machines & Equipments', 'Working Table', 210, array['%working table%']::text[]),
  ('Utensils', 'Aluminium Tray', 220, array['%aluminium tray%']::text[]),
  ('Utensils', 'Bread Knife Glare', 230, array['%bread knife%']::text[]),
  ('Utensils', 'Chicken Cutting Knife', 240, array['%chopper%']::text[]),
  ('Utensils', 'Chopping Board Commercial', 250, array['%chopping board%']::text[]),
  ('Utensils', 'Chopping Knife', 260, array['%chef knife%']::text[]),
  ('Utensils', 'Cleaning Cloths', 270, '{}'::text[]),
  ('Utensils', 'Dustbins 80 Ltr', 280, '{}'::text[]),
  ('Utensils', 'Floor Sieves', 290, '{}'::text[]),
  ('Utensils', 'Pizza Cutter', 300, array['%pizza cutter%']::text[]),
  ('Utensils', 'Pizza Lifter', 310, array['%pizza lifter%']::text[]),
  ('Utensils', 'Pizza Rings 12"', 320, array['%ring%12%','pizza ring']::text[]),
  ('Utensils', 'Pizza Rings 8"', 330, array['%ring%8%','%ring%6%','pizza ring']::text[]),
  ('Utensils', 'Pizza Tray', 340, array['%pizza pan%','%pizza screen%','%pizza aluminium screen%']::text[]),
  ('Utensils', 'Plastic Containers 8x6 Inch', 350, '{}'::text[]),
  ('Utensils', 'Plastic Container 10 Ltr for Chicken', 360, '{}'::text[]),
  ('Utensils', 'Platters Plate with Dip Pits', 370, array['%platter%']::text[]),
  ('Utensils', 'Serving Tray Large', 380, array['%tray 12x16%']::text[]),
  ('Utensils', 'Serving Tray Medium', 390, array['%tray 10x14%']::text[]),
  ('Utensils', 'Serving Tray Small', 400, array['%tray%8x9%']::text[]),
  ('Utensils', 'Shawarma Knife', 410, '{}'::text[]),
  ('Utensils', 'Spatula Wooden', 420, array['%spatula%']::text[]),
  ('Utensils', 'Square Boxes for Storage', 430, '{}'::text[]),
  ('Utensils', 'Steel Buckets', 440, '{}'::text[]),
  ('Utensils', 'Tong', 450, '{}'::text[]),
  ('Utensils', 'Tub Plastic 30 Ltr', 460, '{}'::text[]),
  ('Utensils', 'Wiper and Mops', 470, '{}'::text[]),
  ('Packaging', 'Bucket + Lid', 480, array['%bucket%lid%']::text[]),
  ('Packaging', 'Carry Bag Large', 490, array['%carry bag large%']::text[]),
  ('Packaging', 'Carry Bag Pizza', 500, array['%carry bag pizza%']::text[]),
  ('Packaging', 'Carry Bag Small', 510, array['%carry bag small%','%carry bag medium%']::text[]),
  ('Packaging', 'Packaging Box Large', 520, array['%packing box large%']::text[]),
  ('Packaging', 'Packaging Box Small', 530, array['%packing box small%']::text[]),
  ('Packaging', 'Pizza Box', 540, array['%pizza box%']::text[]),
  ('Packaging', 'Wrap Boxes', 550, array['%wrap cover box%','%duplex box%']::text[]),
  ('Packaging', 'Wrapping Butter Paper', 560, array['%butter paper%','%wrapping paper%']::text[]),
  ('Spices', 'Blazing Spice', 570, array['%blazing%']::text[]),
  ('Spices', 'Black Pepper', 580, array['%black pepper%']::text[]),
  ('Spices', 'Chipotle Spice', 590, array['%chipotle%']::text[]),
  ('Spices', 'Peppery Spices', 600, array['%peppery%']::text[]),
  ('Spices', 'Shawarma Spices', 610, array['%shawarma spice%','%lebanese spice%','%turken spice%']::text[]),
  ('Spices', 'Spice for Marination', 620, array['%spice for%marination%']::text[]),
  ('Sauces', 'Black Olives Can', 630, array['%black olive%']::text[]),
  ('Sauces', 'Cheese Chilli Sauce', 640, array['%cheese chilli%']::text[]),
  ('Sauces', 'Chilli Garlic Sauce', 650, array['%chilli garlic sauce%','%chilli garlic 1%','%garlic chilli spread%']::text[]),
  ('Sauces', 'Cheesy Dressing', 660, array['%cheese%dressing%']::text[]),
  ('Sauces', 'Chilli Flakes Bulk & Sachet', 670, array['%chilli fle%','%chilli flakes%']::text[]),
  ('Sauces', 'Jalapeno Can', 680, array['%jalapeno%']::text[]),
  ('Sauces', 'Mayonnaise', 690, array['%veg mayon%']::text[]),
  ('Sauces', 'Oregano Bulk & Sachet', 700, array['%oreg%']::text[]),
  ('Sauces', 'Pizza Topping Sauce', 710, array['%pizza topping%']::text[]),
  ('Sauces', 'Red Paprika Can', 720, array['%paprika%']::text[]),
  ('Sauces', 'Sachet 8 Gms', 730, array['% 8gm%']::text[]),
  ('Sauces', 'Salsa Mexicana', 740, array['%salsa%']::text[]),
  ('Sauces', 'Snack Dressing', 750, array['%snack topping%']::text[]),
  ('Sauces', 'Tandoori Mayonnaise', 760, array['%tandoori may%']::text[]),
  ('Frozen', 'Aloo Tikki', 770, array['%aloo tikki%']::text[]),
  ('Frozen', 'Chicken Patty', 780, array['%chicken burger patty%']::text[]),
  ('Frozen', 'Chilli Garlic Potato Pops', 790, array['%potato pops%']::text[]),
  ('Frozen', 'French Fries 9mm', 800, array['%french fri%']::text[]),
  ('Frozen', 'Lebanese Kebab', 810, array['%lebanese kebab%']::text[]),
  ('Frozen', 'Masala Fries', 820, array['%masala fries%']::text[]),
  ('Frozen', 'Mozzarella Cheese Blend', 830, array['%moz%']::text[]),
  ('Frozen', 'Paneer', 840, array['%milkymist paneer%','paneer']::text[]),
  ('Frozen', 'Pita Bread', 850, array['%pitta%','%pita bread%']::text[]),
  ('Frozen', 'Turken Kebab', 860, array['%turken kebab%']::text[]),
  ('Frozen', 'Veg Fingers', 870, array['%veg finger%','%veg sticks%']::text[]),
  ('Frozen', 'Veg Nuggets', 880, array['%nugget%']::text[]),
  ('Frozen', 'Veg Patty 80 Gms', 890, array['%veg burg%patty%','%super veg patty%']::text[]),
  ('Frozen', 'Veg Patty Delight 60 Gms', 900, array['%veg burg%patty%','%super veg patty%']::text[]),
  ('Bakery', 'Bun 5"', 910, array['%bun american%','%bun 5%']::text[]),
  ('Bakery', 'Buns 4"', 920, array['%bun 4%']::text[]),
  ('Bakery', 'Pizza Base 6"', 930, array['%pizza base 6%']::text[]),
  ('Bakery', 'Pizza Base 8"', 940, array['%pizza base 8%']::text[]),
  ('Bakery', 'Tortilla 8" Signature Plain', 950, array['%tortilla%']::text[]),
  ('Veggies', 'Beetroot', 960, '{}'::text[]),
  ('Veggies', 'Cabbage', 970, '{}'::text[]),
  ('Veggies', 'Capsicum', 980, '{}'::text[]),
  ('Veggies', 'Carrot', 990, '{}'::text[]),
  ('Veggies', 'Cucumber', 1000, '{}'::text[]),
  ('Veggies', 'Garlic Fresh', 1010, '{}'::text[]),
  ('Veggies', 'Green Chilli', 1020, '{}'::text[]),
  ('Veggies', 'Lemon', 1030, '{}'::text[]),
  ('Veggies', 'Onions', 1040, '{}'::text[]),
  ('Veggies', 'Tomato', 1050, '{}'::text[]),
  ('Disposables', 'Aluminium Foil', 1060, array['%aluminium foil%']::text[]),
  ('Disposables', 'Dip Bowl', 1070, array['%dip bowl%']::text[]),
  ('Disposables', 'Garbage Bag', 1080, array['%garb%']::text[]),
  ('Disposables', 'Glasses', 1090, array['%paper glass%']::text[]),
  ('Disposables', 'Paper Plates', 1100, array['%paper plate%']::text[]),
  ('Disposables', 'Paper Roll POS 78mm', 1110, array['%78mm%','%paper roll%']::text[]),
  ('Disposables', 'Shake Glass', 1120, array['%shake glass%']::text[]),
  ('Disposables', 'Tissue Papers', 1130, array['%tissue%']::text[]),
  ('Chicken', 'Chicken Boneless Breast', 1140, array['%boneless%','%chicken strips%']::text[]),
  ('Chicken', 'Chicken Boneless Thigh', 1150, array['%boneless%']::text[]),
  ('Chicken', 'Chicken Drumsticks', 1160, array['%drumstick%']::text[]),
  ('Chicken', 'Full Chicken', 1170, array['%full chicken%']::text[]),
  ('Flour & Oils', 'Besan', 1180, array['%besan%']::text[]),
  ('Flour & Oils', 'Maida Flour', 1190, array['%maida%']::text[]),
  ('Flour & Oils', 'Palm Oil', 1200, array['%palm%']::text[]),
  ('Flour & Oils', 'Sunflower Oil', 1210, array['%sunflower%']::text[]),
  ('Promotional', 'Menu Display Screen / Clip On', 1220, array['%clip on%','%writing board%']::text[]),
  ('Promotional', 'Neon Light Promotionals', 1230, '{}'::text[]),
  ('Promotional', 'Paper Menu', 1240, '{}'::text[]),
  ('Promotional', 'Promotional Signage', 1250, array['%lollypop%']::text[]),
  ('Promotional', 'Wall Mount Frames', 1260, array['%frame%']::text[]),
  ('Furniture', 'Counter for Cash POS', 1270, '{}'::text[]),
  ('Furniture', 'Seats Family', 1280, '{}'::text[]),
  ('Furniture', 'Seats Regular', 1290, '{}'::text[]),
  ('Furniture', 'Tables', 1300, '{}'::text[]);
end if;
end $$;
