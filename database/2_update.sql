-- =====================================================================
-- WrapStock database update 2: TWO FIRMS (Khatri Trading Company + Classic Food),
-- first admin login, live order updates.
-- Run AFTER 1_setup.sql. Supabase > SQL Editor > New query > paste all > Run. Safe to run again.
-- =====================================================================

-- ---------- Firms = the two companies in Tally ----------
create table if not exists public.firms (
  id uuid primary key default gen_random_uuid(),
  name text not null unique,               -- shown in the app
  tally_company text not null,             -- exact company name in Tally
  sales_type text not null default 'Sales',
  sales_ledger text not null default 'Sales',
  purchase_type text not null default 'Purchase',
  purchase_ledger text not null default 'Purchase',
  unit_party_ledger text not null default 'Manufacturing Unit',
  godown text not null default 'Main Location',
  sort_order int not null default 0,
  created_at timestamptz not null default now()
);
insert into public.firms (name, tally_company, sort_order) values
  ('Khatri Trading Company', 'Khatri Trading Company', 1),
  ('Classic Food', 'Classic Food', 2)
on conflict (name) do nothing;
alter table public.firms enable row level security;
drop policy if exists p_firms_read on public.firms;
create policy p_firms_read on public.firms for select to authenticated
  using (public.my_role() in ('admin','store','helper','unit'));
drop policy if exists p_firms_write on public.firms;
create policy p_firms_write on public.firms for all to authenticated
  using (public.my_role() = 'admin') with check (public.my_role() = 'admin');

-- ---------- Items: each item belongs to a firm ----------
alter table public.items add column if not exists firm_id uuid references public.firms(id);
alter table public.items drop constraint if exists items_tally_name_key;
create unique index if not exists items_firm_tally_name on public.items (firm_id, tally_name);

-- ---------- Party balance in each firm (same ledger name in both companies) ----------
create table if not exists public.party_balances (
  party_id uuid not null references public.parties(id) on delete cascade,
  firm_id uuid not null references public.firms(id) on delete cascade,
  outstanding numeric(14,2) not null default 0,   -- + = party owes this firm
  synced_at timestamptz not null default now(),
  primary key (party_id, firm_id)
);
alter table public.party_balances enable row level security;
drop policy if exists p_bal_read on public.party_balances;
create policy p_bal_read on public.party_balances for select to authenticated
  using (public.is_staff() or party_id = public.my_party());
drop policy if exists p_bal_write on public.party_balances;
create policy p_bal_write on public.party_balances for all to authenticated
  using (public.is_staff()) with check (public.is_staff());

-- ---------- Party statement entries: from which firm ----------
alter table public.party_entries add column if not exists firm_id uuid references public.firms(id);
alter table public.party_entries drop constraint if exists party_entries_tally_guid_key;
create unique index if not exists party_entries_firm_guid on public.party_entries (firm_id, tally_guid);

-- ---------- One order can make up to two invoices (one per firm) ----------
create table if not exists public.order_invoices (
  order_id uuid not null references public.orders(id) on delete cascade,
  firm_id uuid not null references public.firms(id),
  amount numeric(14,2) not null default 0,
  -- pending = to be made/updated in Tally, sent = done, error = Tally refused,
  -- cancel = items removed after it was sent: delete it in Tally
  status text not null default 'pending' check (status in ('pending','sent','error','cancel')),
  tally_vch_no text,
  tally_guid text,
  error text,
  sent_at timestamptz,
  primary key (order_id, firm_id)
);
alter table public.order_invoices enable row level security;
drop policy if exists p_inv_read on public.order_invoices;
create policy p_inv_read on public.order_invoices for select to authenticated
  using (public.my_role() in ('admin','store') or exists
         (select 1 from public.orders o where o.id = order_id and o.party_id = public.my_party()));
drop policy if exists p_inv_write on public.order_invoices;
create policy p_inv_write on public.order_invoices for all to authenticated
  using (public.is_staff()) with check (public.is_staff());

-- Keeps the invoices of an order in line with its items: one per firm that has goods in it.
create or replace function public.refresh_order_invoices(p_order uuid)
returns void language plpgsql security definer set search_path = public as $$
declare r record;
begin
  for r in
    select i.firm_id, sum(l.amount) as amt
      from order_lines l join items i on i.id = l.item_id
     where l.order_id = p_order and l.qty > 0
     group by i.firm_id
  loop
    insert into order_invoices (order_id, firm_id, amount, status)
      values (p_order, r.firm_id, r.amt, 'pending')
    on conflict (order_id, firm_id) do update
      set amount = excluded.amount, status = 'pending', error = null;
  end loop;
  -- a firm whose items were all removed: delete its invoice (in Tally too, if it was made)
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

-- approve / change now also prepare the per-firm invoices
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
    update order_lines set qty = greatest((l->>'qty')::numeric, 0)
     where id = (l->>'line_id')::uuid and order_id = p_id;
  end loop;
  select coalesce(sum(amount), 0) into v_total from order_lines where order_id = p_id;
  update orders set total = v_total, store_note = coalesce(nullif(trim(p_note), ''), store_note)
   where id = p_id;
  perform public.refresh_order_invoices(p_id);
  return jsonb_build_object('total', v_total);
end $$;

-- the party's shop: item name, rate, in stock yes/no (no firm, no stock numbers)
create or replace view public.shop_items with (security_invoker = false) as
  select id, name, category, unit, rate, image_url, sort_order, (stock_qty > 0) as in_stock
    from public.items
   where visible and firm_id is not null;
grant select on public.shop_items to authenticated;

-- old single-company settings are now per firm
delete from public.settings where key in ('tally_company','tally_sales_type','tally_sales_ledger',
  'tally_purchase_type','tally_purchase_ledger','tally_unit_party','tally_godown');

-- ---------- First admin + who am I ----------
create or replace function public.claim_admin(p_name text)
returns text language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception 'Not logged in'; end if;
  if exists (select 1 from profiles where role = 'admin') then
    return coalesce((select role from profiles where user_id = auth.uid()), 'none');
  end if;
  insert into profiles (user_id, name, role) values (auth.uid(), coalesce(nullif(trim(p_name), ''), 'Admin'), 'admin')
  on conflict (user_id) do update set role = 'admin', active = true;
  return 'admin';
end $$;
revoke all on function public.claim_admin(text) from public, anon;
grant execute on function public.claim_admin(text) to authenticated;

create or replace function public.whoami()
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object('role', p.role, 'name', p.name, 'party_id', p.party_id,
                            'party_name', pa.name, 'active', p.active,
                            'has_admin', exists (select 1 from profiles where role = 'admin'))
    from (select auth.uid() as uid) u
    left join profiles p on p.user_id = u.uid
    left join parties pa on pa.id = p.party_id
$$;
revoke all on function public.whoami() from public, anon;
grant execute on function public.whoami() to authenticated;

-- ---------- Store screens update by themselves ----------
do $$ begin
  begin execute 'alter publication supabase_realtime add table public.orders'; exception when others then null; end;
end $$;

grant select, insert, update, delete on all tables in schema public to authenticated;
revoke all on all tables in schema public from anon;
