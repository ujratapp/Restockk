-- =====================================================================
-- WrapStock (working name) - database setup, part 1
-- Store orders, parties, Tally sync, manufacturing unit (private).
-- Supabase > SQL Editor > New query > paste all > Run. Safe to run again.
-- =====================================================================

-- ---------- 1. People and roles ----------
-- Every login has one profile. role:
--   admin  = owner, sees everything
--   store  = store manager (orders, approval, Tally link)
--   helper = store helper (sees approved orders to pack; no prices/accounts)
--   unit   = manufacturing unit manager (private raw materials + production)
--   party  = outlet / franchise (shopping app), linked to one party
create table if not exists public.parties (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  tally_ledger text unique,              -- exact ledger name in Tally
  phone text,
  address text,
  active boolean not null default true,
  outstanding numeric(14,2) not null default 0,   -- from Tally (+ = party owes us)
  outstanding_at timestamptz,
  created_at timestamptz not null default now()
);

create table if not exists public.profiles (
  user_id uuid primary key,              -- = auth.users.id
  name text not null default '',
  role text not null check (role in ('admin','store','helper','unit','party')),
  party_id uuid references public.parties(id) on delete set null,
  active boolean not null default true,
  created_at timestamptz not null default now()
);

create or replace function public.my_role() returns text
language sql stable security definer set search_path = public as $$
  select role from public.profiles where user_id = auth.uid() and active
$$;
create or replace function public.my_party() returns uuid
language sql stable security definer set search_path = public as $$
  select party_id from public.profiles where user_id = auth.uid() and active and role = 'party'
$$;
create or replace function public.is_staff() returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce(public.my_role() in ('admin','store'), false)
$$;

-- ---------- 2. Store items (copied from Tally) ----------
create table if not exists public.items (
  id uuid primary key default gen_random_uuid(),
  tally_name text not null unique,       -- exact stock item name in Tally
  name text not null,                    -- name shown in the app (can be nicer)
  category text not null default 'Other',
  unit text not null default 'Nos',
  rate numeric(12,2) not null default 0, -- selling rate from Tally
  stock_qty numeric(14,3) not null default 0,
  visible boolean not null default true, -- hide an item from parties
  image_url text,
  sort_order int not null default 0,
  synced_at timestamptz,
  updated_at timestamptz not null default now()
);

-- What parties see: no stock quantity, only in stock yes/no
create or replace view public.shop_items with (security_invoker = false) as
  select id, name, category, unit, rate, image_url, sort_order, (stock_qty > 0) as in_stock
    from public.items
   where visible;

-- ---------- 3. Orders ----------
create sequence if not exists public.order_no_seq start 1001;
create table if not exists public.orders (
  id uuid primary key default gen_random_uuid(),
  order_no int not null unique default nextval('public.order_no_seq'),
  party_id uuid not null references public.parties(id),
  status text not null default 'placed'
    check (status in ('placed','approved','packed','dispatched','rejected','cancelled')),
  note text,                             -- party's note
  store_note text,                       -- manager's note / reason
  total numeric(14,2) not null default 0,
  placed_by uuid default auth.uid(),
  placed_at timestamptz not null default now(),
  approved_by uuid, approved_at timestamptz,
  packed_at timestamptz,
  dispatched_at timestamptz,
  bus_name text, bus_no text, bus_driver_phone text,
  bus_departure timestamptz, bus_arrival timestamptz, dispatch_note text,
  printed_at timestamptz,
  tally_status text not null default 'none' check (tally_status in ('none','pending','sent','error')),
  tally_vch_no text, tally_error text, tally_sent_at timestamptz
);
create index if not exists orders_party_idx on public.orders (party_id, placed_at desc);
create index if not exists orders_status_idx on public.orders (status, placed_at desc);

create table if not exists public.order_lines (
  id uuid primary key default gen_random_uuid(),
  order_id uuid not null references public.orders(id) on delete cascade,
  item_id uuid not null references public.items(id),
  qty_ordered numeric(14,3) not null check (qty_ordered >= 0),
  qty numeric(14,3) not null check (qty >= 0),   -- approved quantity (starts = ordered)
  rate numeric(12,2) not null,
  amount numeric(14,2) generated always as (round(qty * rate, 2)) stored
);
create index if not exists order_lines_order_idx on public.order_lines (order_id);

-- ---------- 4. Party accounts (copied from Tally) ----------
-- Invoices, payments, credit notes for each party, for the party's statement.
create table if not exists public.party_entries (
  id uuid primary key default gen_random_uuid(),
  party_id uuid not null references public.parties(id) on delete cascade,
  tally_guid text not null unique,
  vch_type text not null,                -- Sales, Receipt, Credit Note, Journal...
  vch_no text,
  vch_date date not null,
  debit numeric(14,2) not null default 0,  -- party owes more (invoice)
  credit numeric(14,2) not null default 0, -- party paid / credit
  narration text,
  order_id uuid references public.orders(id) on delete set null,
  synced_at timestamptz not null default now()
);
create index if not exists party_entries_idx on public.party_entries (party_id, vch_date desc);

-- ---------- 5. Settings + Tally link status ----------
create table if not exists public.settings (
  key text primary key,
  value text
);
insert into public.settings (key, value) values
  ('tally_url', 'http://localhost:9000'),
  ('tally_company', ''),
  ('tally_sales_type', 'Sales'),          -- voucher type for orders
  ('tally_sales_ledger', 'Sales'),        -- sales account ledger
  ('tally_purchase_type', 'Purchase'),
  ('tally_purchase_ledger', 'Purchase'),
  ('tally_unit_party', 'Manufacturing Unit'),
  ('tally_godown', 'Main Location'),
  ('last_sync', null),
  ('sync_message', null)
on conflict (key) do nothing;

-- ---------- 6. Manufacturing unit (PRIVATE: unit + admin only) ----------
create table if not exists public.unit_materials (      -- raw materials
  id uuid primary key default gen_random_uuid(),
  name text not null unique,
  unit text not null default 'Kg',
  stock_qty numeric(14,3) not null default 0,
  avg_rate numeric(12,2) not null default 0,
  low_level numeric(14,3) not null default 0,
  active boolean not null default true,
  created_at timestamptz not null default now()
);
create table if not exists public.unit_receipts (       -- raw material bought / received
  id uuid primary key default gen_random_uuid(),
  material_id uuid not null references public.unit_materials(id),
  received_on date not null default current_date,
  supplier text,
  qty numeric(14,3) not null check (qty > 0),
  rate numeric(12,2) not null default 0,
  amount numeric(14,2) generated always as (round(qty * rate, 2)) stored,
  bill_no text, note text,
  entered_by uuid default auth.uid(),
  created_at timestamptz not null default now()
);
create table if not exists public.unit_products (       -- finished blends / repacks
  id uuid primary key default gen_random_uuid(),
  name text not null unique,
  unit text not null default 'Kg',
  item_id uuid references public.items(id) on delete set null, -- same item in the store / Tally
  stock_qty numeric(14,3) not null default 0,
  transfer_rate numeric(12,2) not null default 0,              -- rate for the Tally purchase
  active boolean not null default true,
  created_at timestamptz not null default now()
);
create table if not exists public.unit_recipes (        -- how much of each material per 1 unit of product
  product_id uuid not null references public.unit_products(id) on delete cascade,
  material_id uuid not null references public.unit_materials(id),
  qty_per_unit numeric(14,4) not null check (qty_per_unit > 0),
  primary key (product_id, material_id)
);
create table if not exists public.unit_batches (        -- one production batch
  id uuid primary key default gen_random_uuid(),
  batch_no serial,
  product_id uuid not null references public.unit_products(id),
  made_on date not null default current_date,
  qty numeric(14,3) not null check (qty > 0),
  note text,
  entered_by uuid default auth.uid(),
  created_at timestamptz not null default now()
);
create table if not exists public.unit_batch_inputs (   -- materials actually used
  batch_id uuid not null references public.unit_batches(id) on delete cascade,
  material_id uuid not null references public.unit_materials(id),
  qty numeric(14,3) not null check (qty >= 0),
  primary key (batch_id, material_id)
);
create table if not exists public.unit_transfers (      -- finished goods sent to the store
  id uuid primary key default gen_random_uuid(),
  transfer_no serial,
  product_id uuid not null references public.unit_products(id),
  sent_on date not null default current_date,
  qty numeric(14,3) not null check (qty > 0),
  rate numeric(12,2) not null default 0,
  amount numeric(14,2) generated always as (round(qty * rate, 2)) stored,
  note text,
  received boolean not null default false,   -- store confirmed it arrived
  tally_status text not null default 'pending' check (tally_status in ('pending','sent','error','none')),
  tally_vch_no text, tally_error text,
  entered_by uuid default auth.uid(),
  created_at timestamptz not null default now()
);

-- ---------- 7. Row security: who sees what ----------
alter table public.parties enable row level security;
alter table public.profiles enable row level security;
alter table public.items enable row level security;
alter table public.orders enable row level security;
alter table public.order_lines enable row level security;
alter table public.party_entries enable row level security;
alter table public.settings enable row level security;
alter table public.unit_materials enable row level security;
alter table public.unit_receipts enable row level security;
alter table public.unit_products enable row level security;
alter table public.unit_recipes enable row level security;
alter table public.unit_batches enable row level security;
alter table public.unit_batch_inputs enable row level security;
alter table public.unit_transfers enable row level security;

drop policy if exists p_parties_read on public.parties;
create policy p_parties_read on public.parties for select to authenticated
  using (public.is_staff() or id = public.my_party());
drop policy if exists p_parties_write on public.parties;
create policy p_parties_write on public.parties for all to authenticated
  using (public.is_staff()) with check (public.is_staff());

drop policy if exists p_profiles_read on public.profiles;
create policy p_profiles_read on public.profiles for select to authenticated
  using (user_id = auth.uid() or public.my_role() = 'admin');
drop policy if exists p_profiles_write on public.profiles;
create policy p_profiles_write on public.profiles for all to authenticated
  using (public.my_role() = 'admin') with check (public.my_role() = 'admin');

-- items: store staff read/write; helpers + unit read; parties use shop_items (no stock numbers)
drop policy if exists p_items_read on public.items;
create policy p_items_read on public.items for select to authenticated
  using (public.my_role() in ('admin','store','helper','unit'));
drop policy if exists p_items_write on public.items;
create policy p_items_write on public.items for all to authenticated
  using (public.is_staff()) with check (public.is_staff());
grant select on public.shop_items to authenticated;

-- orders: party sees its own; store staff + helpers see all; changes only through the functions below
drop policy if exists p_orders_read on public.orders;
create policy p_orders_read on public.orders for select to authenticated
  using (public.my_role() in ('admin','store','helper') or party_id = public.my_party());
drop policy if exists p_orders_write on public.orders;
create policy p_orders_write on public.orders for update to authenticated
  using (public.is_staff()) with check (public.is_staff());
drop policy if exists p_lines_read on public.order_lines;
create policy p_lines_read on public.order_lines for select to authenticated
  using (exists (select 1 from public.orders o where o.id = order_id
                  and (public.my_role() in ('admin','store','helper') or o.party_id = public.my_party())));

drop policy if exists p_entries_read on public.party_entries;
create policy p_entries_read on public.party_entries for select to authenticated
  using (public.is_staff() or party_id = public.my_party());
drop policy if exists p_entries_write on public.party_entries;
create policy p_entries_write on public.party_entries for all to authenticated
  using (public.is_staff()) with check (public.is_staff());

drop policy if exists p_settings on public.settings;
create policy p_settings on public.settings for all to authenticated
  using (public.is_staff()) with check (public.is_staff());

-- manufacturing unit: ONLY unit managers and admin. Store, helpers and parties see nothing.
do $$
declare t text;
begin
  foreach t in array array['unit_materials','unit_receipts','unit_products','unit_recipes',
                           'unit_batches','unit_batch_inputs'] loop
    execute format('drop policy if exists p_unit on public.%I', t);
    execute format($p$create policy p_unit on public.%I for all to authenticated
                     using (public.my_role() in ('unit','admin'))
                     with check (public.my_role() in ('unit','admin'))$p$, t);
  end loop;
end $$;
-- transfers: unit creates them; the store sees them (to receive + send to Tally)
drop policy if exists p_transfers_unit on public.unit_transfers;
create policy p_transfers_unit on public.unit_transfers for all to authenticated
  using (public.my_role() in ('unit','admin')) with check (public.my_role() in ('unit','admin'));
drop policy if exists p_transfers_store on public.unit_transfers;
create policy p_transfers_store on public.unit_transfers for select to authenticated
  using (public.my_role() = 'store');
drop policy if exists p_transfers_store_upd on public.unit_transfers;
create policy p_transfers_store_upd on public.unit_transfers for update to authenticated
  using (public.my_role() = 'store') with check (public.my_role() = 'store');

-- store sees which product a transfer is (name only), not recipes or materials
create or replace view public.store_transfers with (security_invoker = false) as
  select t.id, t.transfer_no, t.sent_on, t.qty, t.rate, t.amount, t.note, t.received,
         t.tally_status, t.tally_vch_no, t.tally_error, t.created_at,
         p.name as product_name, p.unit, i.tally_name, i.id as item_id
    from public.unit_transfers t
    join public.unit_products p on p.id = t.product_id
    left join public.items i on i.id = p.item_id
   where public.my_role() in ('admin','store');
grant select on public.store_transfers to authenticated;

-- ---------- 8. Functions (all money/stock changes go through these) ----------

-- Party places an order: rates come from the items table, never from the phone.
create or replace function public.place_order(p_lines jsonb, p_note text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_party uuid := public.my_party();
  v_order uuid; v_no int; v_total numeric := 0; l jsonb; it record; q numeric;
begin
  if v_party is null then raise exception 'Not a party login'; end if;
  if jsonb_array_length(coalesce(p_lines, '[]')) = 0 then raise exception 'Cart is empty'; end if;
  insert into orders (party_id, note) values (v_party, nullif(trim(p_note), ''))
    returning id, order_no into v_order, v_no;
  for l in select * from jsonb_array_elements(p_lines) loop
    q := (l->>'qty')::numeric;
    if q is null or q <= 0 then continue; end if;
    select id, rate, visible, stock_qty into it from items where id = (l->>'item_id')::uuid;
    if not found or not it.visible then raise exception 'Item not available'; end if;
    insert into order_lines (order_id, item_id, qty_ordered, qty, rate) values (v_order, it.id, q, q, it.rate);
  end loop;
  select coalesce(sum(amount), 0) into v_total from order_lines where order_id = v_order;
  if v_total = 0 and not exists (select 1 from order_lines where order_id = v_order) then
    raise exception 'Cart is empty';
  end if;
  update orders set total = v_total where id = v_order;
  return jsonb_build_object('id', v_order, 'order_no', v_no, 'total', v_total);
end $$;

-- Party cancels its own order while it is still waiting for approval
create or replace function public.cancel_my_order(p_id uuid)
returns void language plpgsql security definer set search_path = public as $$
begin
  update orders set status = 'cancelled'
   where id = p_id and party_id = public.my_party() and status = 'placed';
  if not found then raise exception 'This order can no longer be cancelled'; end if;
end $$;

-- Store manager approves (quantities may be changed; 0 = not sending that item).
-- p_lines = [{"line_id": "...", "qty": 5}, ...]. Marks it for the Tally invoice.
create or replace function public.approve_order(p_id uuid, p_lines jsonb default '[]', p_note text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_total numeric; l jsonb;
begin
  if not public.is_staff() then raise exception 'Only the store manager can approve'; end if;
  perform 1 from orders where id = p_id and status in ('placed','approved') for update;
  if not found then raise exception 'Order is not waiting for approval'; end if;
  for l in select * from jsonb_array_elements(coalesce(p_lines, '[]')) loop
    update order_lines set qty = greatest((l->>'qty')::numeric, 0)
     where id = (l->>'line_id')::uuid and order_id = p_id;
  end loop;
  select coalesce(sum(amount), 0) into v_total from order_lines where order_id = p_id;
  update orders set status = 'approved', total = v_total,
         approved_by = coalesce(approved_by, auth.uid()), approved_at = coalesce(approved_at, now()),
         store_note = coalesce(nullif(trim(p_note), ''), store_note),
         tally_status = 'pending', tally_error = null
   where id = p_id;
  return jsonb_build_object('total', v_total);
end $$;

-- Change quantities after approval (short at packing). Tally invoice is updated on the next sync.
create or replace function public.change_order(p_id uuid, p_lines jsonb, p_note text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_total numeric; l jsonb;
begin
  if not public.is_staff() then raise exception 'Only the store manager can change an order'; end if;
  perform 1 from orders where id = p_id and status in ('approved','packed','dispatched') for update;
  if not found then raise exception 'Order not found'; end if;
  for l in select * from jsonb_array_elements(coalesce(p_lines, '[]')) loop
    update order_lines set qty = greatest((l->>'qty')::numeric, 0)
     where id = (l->>'line_id')::uuid and order_id = p_id;
  end loop;
  select coalesce(sum(amount), 0) into v_total from order_lines where order_id = p_id;
  update orders set total = v_total, tally_status = 'pending', tally_error = null,
         store_note = coalesce(nullif(trim(p_note), ''), store_note)
   where id = p_id;
  return jsonb_build_object('total', v_total);
end $$;

create or replace function public.reject_order(p_id uuid, p_reason text)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.is_staff() then raise exception 'Only the store manager can reject'; end if;
  update orders set status = 'rejected', store_note = nullif(trim(p_reason), '')
   where id = p_id and status = 'placed';
  if not found then raise exception 'Only orders waiting for approval can be rejected'; end if;
end $$;

-- Helpers / manager mark packed
create or replace function public.mark_packed(p_id uuid)
returns void language plpgsql security definer set search_path = public as $$
begin
  if public.my_role() not in ('admin','store','helper') then raise exception 'Not allowed'; end if;
  update orders set status = 'packed', packed_at = now() where id = p_id and status = 'approved';
  if not found then raise exception 'Order is not approved yet'; end if;
end $$;

-- Dispatch with bus details (shown to the party)
create or replace function public.mark_dispatched(p_id uuid, p_bus_name text, p_bus_no text,
  p_driver_phone text, p_departure timestamptz, p_arrival timestamptz, p_note text)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.is_staff() then raise exception 'Only the store manager can dispatch'; end if;
  update orders set status = 'dispatched', dispatched_at = coalesce(dispatched_at, now()),
         bus_name = nullif(trim(p_bus_name), ''), bus_no = nullif(trim(p_bus_no), ''),
         bus_driver_phone = nullif(trim(p_driver_phone), ''),
         bus_departure = p_departure, bus_arrival = p_arrival,
         dispatch_note = nullif(trim(p_note), '')
   where id = p_id and status in ('approved','packed','dispatched');
  if not found then raise exception 'Order is not approved yet'; end if;
end $$;

-- Unit: raw material received (stock + average rate)
create or replace function public.unit_receive(p_material uuid, p_qty numeric, p_rate numeric,
  p_date date, p_supplier text, p_bill text, p_note text)
returns void language plpgsql security definer set search_path = public as $$
begin
  if public.my_role() not in ('unit','admin') then raise exception 'Not allowed'; end if;
  insert into unit_receipts (material_id, received_on, supplier, qty, rate, bill_no, note)
    values (p_material, coalesce(p_date, current_date), nullif(trim(p_supplier),''), p_qty,
            coalesce(p_rate, 0), nullif(trim(p_bill),''), nullif(trim(p_note),''));
  update unit_materials
     set avg_rate = case when stock_qty + p_qty > 0 and coalesce(p_rate,0) > 0
                         then round((greatest(stock_qty,0) * avg_rate + p_qty * p_rate) / (greatest(stock_qty,0) + p_qty), 2)
                         else avg_rate end,
         stock_qty = stock_qty + p_qty
   where id = p_material;
end $$;

-- Unit: one production batch. p_inputs = [{"material_id": "...", "qty": 2.5}, ...]
-- (the app fills these from the recipe; the manager can change them)
create or replace function public.unit_make_batch(p_product uuid, p_qty numeric, p_date date,
  p_inputs jsonb, p_note text)
returns int language plpgsql security definer set search_path = public as $$
declare v_batch uuid; v_no int; l jsonb;
begin
  if public.my_role() not in ('unit','admin') then raise exception 'Not allowed'; end if;
  if p_qty is null or p_qty <= 0 then raise exception 'Enter the quantity made'; end if;
  insert into unit_batches (product_id, made_on, qty, note)
    values (p_product, coalesce(p_date, current_date), p_qty, nullif(trim(p_note),''))
    returning id, batch_no into v_batch, v_no;
  for l in select * from jsonb_array_elements(coalesce(p_inputs, '[]')) loop
    if (l->>'qty')::numeric > 0 then
      insert into unit_batch_inputs (batch_id, material_id, qty)
        values (v_batch, (l->>'material_id')::uuid, (l->>'qty')::numeric);
      update unit_materials set stock_qty = stock_qty - (l->>'qty')::numeric
       where id = (l->>'material_id')::uuid;
    end if;
  end loop;
  update unit_products set stock_qty = stock_qty + p_qty where id = p_product;
  return v_no;
end $$;

-- Unit: send finished goods to the store (becomes a Purchase in Tally on the next sync)
create or replace function public.unit_send_to_store(p_product uuid, p_qty numeric, p_rate numeric,
  p_date date, p_note text)
returns int language plpgsql security definer set search_path = public as $$
declare v_no int; v_stock numeric; v_item uuid;
begin
  if public.my_role() not in ('unit','admin') then raise exception 'Not allowed'; end if;
  select stock_qty, item_id into v_stock, v_item from unit_products where id = p_product for update;
  if not found then raise exception 'Product not found'; end if;
  if v_item is null then raise exception 'Link this product to a store item first'; end if;
  if p_qty is null or p_qty <= 0 then raise exception 'Enter the quantity'; end if;
  if p_qty > v_stock then raise exception 'Only % in stock', v_stock; end if;
  insert into unit_transfers (product_id, sent_on, qty, rate, note)
    values (p_product, coalesce(p_date, current_date), p_qty, coalesce(p_rate, 0), nullif(trim(p_note),''))
    returning transfer_no into v_no;
  update unit_products set stock_qty = stock_qty - p_qty where id = p_product;
  return v_no;
end $$;

revoke all on function public.place_order(jsonb, text) from public, anon;
revoke all on function public.cancel_my_order(uuid) from public, anon;
revoke all on function public.approve_order(uuid, jsonb, text) from public, anon;
revoke all on function public.change_order(uuid, jsonb, text) from public, anon;
revoke all on function public.reject_order(uuid, text) from public, anon;
revoke all on function public.mark_packed(uuid) from public, anon;
revoke all on function public.mark_dispatched(uuid, text, text, text, timestamptz, timestamptz, text) from public, anon;
revoke all on function public.unit_receive(uuid, numeric, numeric, date, text, text, text) from public, anon;
revoke all on function public.unit_make_batch(uuid, numeric, date, jsonb, text) from public, anon;
revoke all on function public.unit_send_to_store(uuid, numeric, numeric, date, text) from public, anon;
grant execute on function public.place_order(jsonb, text), public.cancel_my_order(uuid),
  public.approve_order(uuid, jsonb, text), public.change_order(uuid, jsonb, text),
  public.reject_order(uuid, text), public.mark_packed(uuid),
  public.mark_dispatched(uuid, text, text, text, timestamptz, timestamptz, text),
  public.unit_receive(uuid, numeric, numeric, date, text, text, text),
  public.unit_make_batch(uuid, numeric, date, jsonb, text),
  public.unit_send_to_store(uuid, numeric, numeric, date, text) to authenticated;

-- ---------- 9. Access for the app (logged-in users only; row security above still decides what each sees) ----------
grant usage on schema public to authenticated;
grant select, insert, update, delete on all tables in schema public to authenticated;
grant usage, select on all sequences in schema public to authenticated;
revoke all on all tables in schema public from anon;

-- ---------- 10. First admin ----------
-- After signing up in the app with your email, run ONCE (replace the email):
--   insert into public.profiles (user_id, name, role)
--   select id, 'Naeem', 'admin' from auth.users where email = 'YOUR@EMAIL.com'
--   on conflict (user_id) do update set role = 'admin';
