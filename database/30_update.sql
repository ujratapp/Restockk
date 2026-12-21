-- Restockk update 30 (21 Dec 2026): LOCAL SUPPLIERS (owner only)
-- Local suppliers (kirana, eggs, milk & paneer...) who supply Wrapstick QSR and Wrapstick 1 No.
-- and are paid every ~15 days. Their handwritten slips are photographed, read by the slip reader
-- (edge function "read-slip"), checked (sums, rates higher than usual) and kept as a ledger:
-- slips (+) and payments (−) → outstanding. Over the supplier's limit → "time to pay" alert.
-- Everything here is visible to the OWNER login only (is_owner()), never to outlets or the store.

create table if not exists public.ls_suppliers (
  id uuid primary key default gen_random_uuid(),
  name text not null unique,
  phone text,
  pay_limit numeric(14,2) not null default 0,       -- alert when outstanding reaches this (0 = no alert)
  pay_days int not null default 15,                 -- usual payment cycle (days)
  outlets text not null default 'Wrapstick QSR, Wrapstick 1 No.',
  notes text,
  active boolean not null default true,
  created_at timestamptz not null default now()
);

create table if not exists public.ls_slips (
  id uuid primary key default gen_random_uuid(),
  supplier_id uuid not null references public.ls_suppliers(id) on delete restrict,
  slip_date date not null default current_date,
  slip_no text,
  outlet text,                                      -- which outlet got the goods
  total numeric(14,2) not null check (total >= 0),  -- amount added to the ledger (checked by the owner)
  written_total numeric(14,2),                      -- total as written on the slip
  items_total numeric(14,2),                        -- sum of the item lines
  flags text[] not null default '{}',               -- what looked wrong when it was read
  photos text[] not null default '{}',              -- storage paths in bucket "slips"
  note text,
  read_by text,                                     -- reader model / 'manual'
  created_at timestamptz not null default now()
);
create index if not exists ls_slips_sup on public.ls_slips (supplier_id, slip_date);

create table if not exists public.ls_slip_lines (
  id uuid primary key default gen_random_uuid(),
  slip_id uuid not null references public.ls_slips(id) on delete cascade,
  line_no int not null default 0,
  name text not null,
  qty numeric(14,3),
  unit text,
  rate numeric(14,2),
  amount numeric(14,2),
  usual_rate numeric(14,2),                         -- this supplier's usual rate for the item when read
  flag text                                         -- 'rate_up', 'calc', … (null = fine)
);
create index if not exists ls_lines_slip on public.ls_slip_lines (slip_id);

create table if not exists public.ls_payments (
  id uuid primary key default gen_random_uuid(),
  supplier_id uuid not null references public.ls_suppliers(id) on delete restrict,
  paid_on date not null default current_date,
  amount numeric(14,2) not null check (amount > 0),
  mode text,                                        -- cash / UPI / bank …
  note text,
  created_at timestamptz not null default now()
);
create index if not exists ls_pay_sup on public.ls_payments (supplier_id, paid_on);

alter table public.ls_suppliers enable row level security;
alter table public.ls_slips enable row level security;
alter table public.ls_slip_lines enable row level security;
alter table public.ls_payments enable row level security;
drop policy if exists p_owner on public.ls_suppliers;
drop policy if exists p_owner on public.ls_slips;
drop policy if exists p_owner on public.ls_slip_lines;
drop policy if exists p_owner on public.ls_payments;
create policy p_owner on public.ls_suppliers for all to authenticated using (public.is_owner()) with check (public.is_owner());
create policy p_owner on public.ls_slips for all to authenticated using (public.is_owner()) with check (public.is_owner());
create policy p_owner on public.ls_slip_lines for all to authenticated using (public.is_owner()) with check (public.is_owner());
create policy p_owner on public.ls_payments for all to authenticated using (public.is_owner()) with check (public.is_owner());

-- outstanding per supplier
create or replace view public.ls_balance with (security_invoker = true) as
select s.id, s.name, s.phone, s.pay_limit, s.pay_days, s.outlets, s.notes, s.active,
       coalesce(b.billed, 0) as billed, coalesce(p.paid, 0) as paid,
       coalesce(b.billed, 0) - coalesce(p.paid, 0) as outstanding,
       b.slips, b.last_slip, p.last_paid,
       (s.pay_limit > 0 and coalesce(b.billed, 0) - coalesce(p.paid, 0) >= s.pay_limit) as over_limit
  from public.ls_suppliers s
  left join (select supplier_id, sum(total) billed, count(*) slips, max(slip_date) last_slip
               from public.ls_slips group by 1) b on b.supplier_id = s.id
  left join (select supplier_id, sum(amount) paid, max(paid_on) last_paid
               from public.ls_payments group by 1) p on p.supplier_id = s.id;

-- item name as a match key: lower case, no extra spaces / punctuation
create or replace function public.ls_key(t text) returns text language sql immutable as $$
  select trim(regexp_replace(lower(coalesce(t, '')), '[^a-z0-9\u0900-\u097f]+', ' ', 'g'))
$$;

-- check freshly read lines against this supplier's earlier slips:
-- usual rate = median of the last 5 rates of the same item (same unit) before this slip.
create or replace function public.ls_check(p_supplier uuid, p_lines jsonb, p_date date default current_date)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare out jsonb := '[]'; l jsonb; usual numeric; q numeric; r numeric; a numeric; f text; seen int;
begin
  if not public.is_owner() then raise exception 'Owner only'; end if;
  for l in select * from jsonb_array_elements(coalesce(p_lines, '[]')) loop
    q := nullif(l->>'qty', '')::numeric; r := nullif(l->>'rate', '')::numeric; a := nullif(l->>'amount', '')::numeric;
    select percentile_cont(0.5) within group (order by x.rate), count(*) into usual, seen from (
      select sl.rate from ls_slip_lines sl join ls_slips s on s.id = sl.slip_id
       where s.supplier_id = p_supplier and sl.rate > 0 and s.slip_date <= coalesce(p_date, current_date)
         and ls_key(sl.name) = ls_key(l->>'name')
         and (coalesce(ls_key(sl.unit), '') = coalesce(ls_key(l->>'unit'), '') or ls_key(sl.unit) = '' or ls_key(l->>'unit') = '')
       order by s.slip_date desc, s.created_at desc limit 5) x;
    f := null;
    if q is not null and r is not null and a is not null and abs(q * r - a) > greatest(1, abs(a) * 0.01) then f := 'calc';
    elsif usual is not null and r is not null and r > usual * 1.02 then f := 'rate_up';
    elsif seen = 0 then f := 'new';
    end if;
    out := out || jsonb_build_array(l || jsonb_build_object('usual_rate', round(usual::numeric, 2), 'flag', f));
  end loop;
  return out;
end $$;

-- save a slip with its lines in one go
create or replace function public.ls_save_slip(p jsonb)
returns uuid language plpgsql security definer set search_path = public as $$
declare v uuid; l jsonb; k int := 0;
begin
  if not public.is_owner() then raise exception 'Owner only'; end if;
  insert into ls_slips (supplier_id, slip_date, slip_no, outlet, total, written_total, items_total, flags, photos, note, read_by)
  values ((p->>'supplier_id')::uuid, coalesce(nullif(p->>'slip_date', '')::date, current_date), nullif(p->>'slip_no', ''),
          nullif(p->>'outlet', ''), (p->>'total')::numeric, nullif(p->>'written_total', '')::numeric,
          nullif(p->>'items_total', '')::numeric,
          coalesce((select array_agg(x) from jsonb_array_elements_text(coalesce(p->'flags', '[]')) x), '{}'),
          coalesce((select array_agg(x) from jsonb_array_elements_text(coalesce(p->'photos', '[]')) x), '{}'),
          nullif(p->>'note', ''), nullif(p->>'read_by', ''))
  returning id into v;
  for l in select * from jsonb_array_elements(coalesce(p->'lines', '[]')) loop
    if coalesce(trim(l->>'name'), '') = '' then continue; end if;
    k := k + 1;
    insert into ls_slip_lines (slip_id, line_no, name, qty, unit, rate, amount, usual_rate, flag)
    values (v, k, trim(l->>'name'), nullif(l->>'qty', '')::numeric, nullif(l->>'unit', ''), nullif(l->>'rate', '')::numeric,
            nullif(l->>'amount', '')::numeric, nullif(l->>'usual_rate', '')::numeric, nullif(l->>'flag', ''));
  end loop;
  return v;
end $$;

revoke all on function public.ls_check(uuid, jsonb, date) from public, anon;
revoke all on function public.ls_save_slip(jsonb) from public, anon;
grant execute on function public.ls_check(uuid, jsonb, date) to authenticated;
grant execute on function public.ls_save_slip(jsonb) to authenticated;

-- slip photos: private bucket, owner only
insert into storage.buckets (id, name, public) values ('slips', 'slips', false) on conflict (id) do nothing;
drop policy if exists slips_owner on storage.objects;
create policy slips_owner on storage.objects for all to authenticated
  using (bucket_id = 'slips' and public.is_owner()) with check (bucket_id = 'slips' and public.is_owner());

-- the three suppliers to start with (more can be added in the app)
insert into public.ls_suppliers (name) values ('Tanwar Kirana Store'), ('Amjad Egg Supplier'), ('Milk & Paneer Supplier')
on conflict (name) do nothing;
