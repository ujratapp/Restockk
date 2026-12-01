-- Restockk update 18 (27 Nov 2026): TEST bills in the app (for the trial period) + each outlet's usual products on top
--  Chosen outlets (Tally screen -> "TEST bills in the app") see the bills, payments, ledger and
--  amount due from the TEST copy companies instead of the real ones.
--  The store PC reads them from the TEST companies, only for those outlets (light on Tally).
--  Real data is kept as before, in its own tables. Switching an outlet back shows its real data again.
-- Run in Supabase: SQL Editor -> paste ALL of this -> Run. Safe to run again.

alter table public.parties add column if not exists test_bills boolean not null default false;

-- TEST copies of the outlet ledger tables
create table if not exists public.party_entries_test (
  id uuid primary key default gen_random_uuid(),
  party_id uuid not null references public.parties(id) on delete cascade,
  firm_id uuid references public.firms(id),
  tally_guid text not null,
  vch_type text not null,
  vch_no text,
  vch_date date not null,
  debit numeric(14,2) not null default 0,
  credit numeric(14,2) not null default 0,
  narration text,
  reference text,
  items jsonb,
  order_id uuid references public.orders(id) on delete set null,
  synced_at timestamptz not null default now()
);
create unique index if not exists party_entries_test_firm_guid on public.party_entries_test (firm_id, tally_guid);
create index if not exists party_entries_test_idx on public.party_entries_test (party_id, vch_date desc);

create table if not exists public.party_balances_test (
  party_id uuid not null references public.parties(id) on delete cascade,
  firm_id uuid not null references public.firms(id) on delete cascade,
  outstanding numeric(14,2) not null default 0,
  synced_at timestamptz not null default now(),
  primary key (party_id, firm_id)
);

alter table public.party_entries_test enable row level security;
alter table public.party_balances_test enable row level security;
drop policy if exists p_entries_test_read on public.party_entries_test;
create policy p_entries_test_read on public.party_entries_test for select to authenticated
  using (public.is_staff() or party_id = public.my_party());
drop policy if exists p_bal_test_read on public.party_balances_test;
create policy p_bal_test_read on public.party_balances_test for select to authenticated
  using (public.is_staff() or party_id = public.my_party());
-- (writes only through tally_sync_test below)

-- does this outlet see TEST bills? (null = the logged-in outlet)
create or replace function public.party_test_bills(p_party uuid default null)
returns boolean language sql stable security definer set search_path = public as $$
  select coalesce((select p.test_bills from parties p
                    where p.id = coalesce(p_party, public.my_party())
                      and (public.is_staff() or p.id = public.my_party())), false)
$$;
revoke all on function public.party_test_bills(uuid) from public, anon;
grant execute on function public.party_test_bills(uuid) to authenticated;

-- owner / manager: the outlets that see TEST bills
create or replace function public.set_test_bill_parties(p_parties uuid[])
returns int language plpgsql security definer set search_path = public as $$
declare v int;
begin
  if not public.is_staff() then raise exception 'Only the owner or store manager can do this'; end if;
  update parties set test_bills = (id = any(coalesce(p_parties, '{}')))
   where test_bills is distinct from (id = any(coalesce(p_parties, '{}')));
  select count(*) into v from parties where test_bills;
  return v;
end $$;
revoke all on function public.set_test_bill_parties(uuid[]) from public, anon;
grant execute on function public.set_test_bill_parties(uuid[]) to authenticated;

-- the store PC saves what it read from a TEST company (only for outlets with test_bills)
-- p_balances: [{"name","balance"}]   p_entries: same as tally_sync_entries
create or replace function public.tally_sync_test(p_firm uuid, p_from date, p_to date,
                                                  p_entries jsonb, p_balances jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare x jsonb; v_party uuid; n int := 0; nb int := 0; guids text[] := '{}';
begin
  if not public.is_staff() then raise exception 'Only the store manager can sync'; end if;
  for x in select * from jsonb_array_elements(coalesce(p_balances, '[]')) loop
    select id into v_party from parties where test_bills and lower(tally_ledger) = lower(x->>'name');
    if v_party is null then continue; end if;
    insert into party_balances_test (party_id, firm_id, outstanding, synced_at)
      values (v_party, p_firm, coalesce((x->>'balance')::numeric, 0), now())
    on conflict (party_id, firm_id) do update set outstanding = excluded.outstanding, synced_at = now();
    nb := nb + 1;
  end loop;
  if p_from is not null and p_to is not null then
    for x in select * from jsonb_array_elements(coalesce(p_entries, '[]')) loop
      select id into v_party from parties where test_bills and lower(tally_ledger) = lower(x->>'party');
      if v_party is null then continue; end if;
      guids := guids || (x->>'guid');
      insert into party_entries_test (party_id, firm_id, tally_guid, vch_type, vch_no, vch_date, debit, credit,
                                      narration, reference, items, order_id, synced_at)
      values (v_party, p_firm, x->>'guid', coalesce(x->>'type', ''), x->>'no', (x->>'date')::date,
              coalesce((x->>'debit')::numeric, 0), coalesce((x->>'credit')::numeric, 0),
              nullif(x->>'narration', ''), nullif(x->>'reference', ''), x->'items',
              (select id from orders where 'WS-' || order_no = x->>'reference' limit 1), now())
      on conflict (firm_id, tally_guid) do update set
        party_id = excluded.party_id, vch_type = excluded.vch_type, vch_no = excluded.vch_no,
        vch_date = excluded.vch_date, debit = excluded.debit, credit = excluded.credit,
        narration = excluded.narration, reference = excluded.reference, items = excluded.items,
        order_id = coalesce(excluded.order_id, party_entries_test.order_id), synced_at = now();
      n := n + 1;
    end loop;
    delete from party_entries_test e
     where e.firm_id = p_firm and e.vch_date between p_from and p_to and not (e.tally_guid = any(guids))
       and e.party_id in (select id from parties where test_bills);
  end if;
  return jsonb_build_object('entries', n, 'balances', nb);
end $$;
revoke all on function public.tally_sync_test(uuid, date, date, jsonb, jsonb) from public, anon;
grant execute on function public.tally_sync_test(uuid, date, date, jsonb, jsonb) to authenticated;

-- credit reminder: uses the TEST amount due for outlets on TEST bills
create or replace function public.my_credit()
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'limit', p.credit_limit,
    'outstanding', case when p.test_bills
      then coalesce((select sum(outstanding) from party_balances_test b where b.party_id = p.id), 0)
      else coalesce((select sum(outstanding) from party_balances b where b.party_id = p.id), 0) end)
  from parties p where p.id = public.my_party()
$$;
revoke all on function public.my_credit() from public, anon;
grant execute on function public.my_credit() to authenticated;

-- ---------- the outlet's usual products (shown on top of its shop) ----------
-- how many of the outlet's orders in the last 120 days had each product (key = outlet name of the product)
create or replace function public.my_usual()
returns table (product text, times int, last_at timestamptz)
language sql stable security definer set search_path = public as $$
  select public.item_group(i.name, i.unit) as product, count(distinct o.id)::int as times, max(o.placed_at) as last_at
    from orders o
    join order_lines l on l.order_id = o.id
    join items i on i.id = l.item_id
   where o.party_id = public.my_party()
     and o.status not in ('rejected','cancelled')
     and coalesce(o.booking, false) = false
     and o.placed_at > now() - interval '120 days'
   group by 1
$$;
revoke all on function public.my_usual() from public, anon;
grant execute on function public.my_usual() to authenticated;

-- check: should show 1, 1 and 1
select (select count(*) from pg_proc where proname = 'tally_sync_test') as test_sync_ready,
       (select count(*) from pg_proc where proname = 'set_test_bill_parties') as test_parties_ready,
       (select count(*) from pg_proc where proname = 'my_usual') as usual_ready;
