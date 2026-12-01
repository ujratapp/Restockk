-- Restockk update 19 (27 Nov 2026): bill PDF + statement PDF in the same layout as the Tally prints
--  Each firm's print heading (name, address, GSTIN...) as on its Tally invoice, and whether the
--  HSN/SAC column is printed. The outlet's ledger name + state for the "Buyer (Bill to)" box.
-- Run in Supabase: SQL Editor -> paste ALL of this -> Run. Safe to run again.

alter table public.firms add column if not exists print_name text;
alter table public.firms add column if not exists print_address text;      -- one line per row
alter table public.firms add column if not exists print_show_hsn boolean not null default false;

-- from the Tally invoice samples (27 Nov 2026). Change here if the Tally print changes.
update public.firms set print_name = 'Classic Food',
                        print_address = 'Jhunjhunun',
                        print_show_hsn = false
 where name = 'Classic Food';

update public.firms set print_name = 'KHATRI TRADING COMPANY',
                        print_address = 'PLOT No 1-2, Gandhinagar Colony, Churu Bypass' || chr(10) ||
                                        'Jhunjhunu' || chr(10) ||
                                        'Rajasthan' || chr(10) ||
                                        'GSTIN/UIN: 08AIQPA8666E1ZY' || chr(10) ||
                                        'State Name :  Rajasthan, Code : 08' || chr(10) ||
                                        'E-Mail : ktc.jjn@gmail.com',
                        print_show_hsn = true
 where name = 'Khatri Trading Company';

-- the outlet's name as in Tally and its state (for the bill); null = the logged-in outlet
create or replace function public.party_bill_info(p_party uuid default null)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object('ledger', coalesce(nullif(p.tally_ledger, ''), p.name), 'state', coalesce(p.state, ''),
                            'address', coalesce(p.address, ''), 'phone', coalesce(p.phone, ''))
    from parties p
   where p.id = coalesce(p_party, public.my_party())
     and (public.is_staff() or p.id = public.my_party())
$$;
revoke all on function public.party_bill_info(uuid) from public, anon;
grant execute on function public.party_bill_info(uuid) to authenticated;

-- "Particulars" column of the ledger (Sales Account, Bank A/c ...), as in Tally's ledger print
alter table public.party_entries add column if not exists particulars text;
alter table public.party_entries_test add column if not exists particulars text;

create or replace function public.tally_sync_entries(p_firm uuid, p_from date, p_to date, p_entries jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare x jsonb; v_party uuid; n int := 0; skipped int := 0; guids text[] := '{}';
begin
  if not public.is_staff() then raise exception 'Only the store manager can sync'; end if;
  for x in select * from jsonb_array_elements(coalesce(p_entries, '[]')) loop
    select id into v_party from parties where lower(tally_ledger) = lower(x->>'party');
    if v_party is null then skipped := skipped + 1; continue; end if;
    guids := guids || (x->>'guid');
    insert into party_entries (party_id, firm_id, tally_guid, vch_type, vch_no, vch_date, debit, credit,
                               narration, reference, items, particulars, order_id, synced_at)
    values (v_party, p_firm, x->>'guid', coalesce(x->>'type', ''), x->>'no', (x->>'date')::date,
            coalesce((x->>'debit')::numeric, 0), coalesce((x->>'credit')::numeric, 0),
            nullif(x->>'narration', ''), nullif(x->>'reference', ''), x->'items', nullif(x->>'particulars', ''),
            (select id from orders where 'WS-' || order_no = x->>'reference' limit 1), now())
    on conflict (firm_id, tally_guid) do update set
      party_id = excluded.party_id, vch_type = excluded.vch_type, vch_no = excluded.vch_no,
      vch_date = excluded.vch_date, debit = excluded.debit, credit = excluded.credit,
      narration = excluded.narration, reference = excluded.reference, items = excluded.items,
      particulars = excluded.particulars,
      order_id = coalesce(excluded.order_id, party_entries.order_id), synced_at = now();
    n := n + 1;
  end loop;
  delete from party_entries
   where firm_id = p_firm and vch_date between p_from and p_to and not (tally_guid = any(guids));
  return jsonb_build_object('entries', n, 'skipped', skipped);
end $$;
revoke all on function public.tally_sync_entries(uuid, date, date, jsonb) from public, anon;
grant execute on function public.tally_sync_entries(uuid, date, date, jsonb) to authenticated;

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
                                      narration, reference, items, particulars, order_id, synced_at)
      values (v_party, p_firm, x->>'guid', coalesce(x->>'type', ''), x->>'no', (x->>'date')::date,
              coalesce((x->>'debit')::numeric, 0), coalesce((x->>'credit')::numeric, 0),
              nullif(x->>'narration', ''), nullif(x->>'reference', ''), x->'items', nullif(x->>'particulars', ''),
              (select id from orders where 'WS-' || order_no = x->>'reference' limit 1), now())
      on conflict (firm_id, tally_guid) do update set
        party_id = excluded.party_id, vch_type = excluded.vch_type, vch_no = excluded.vch_no,
        vch_date = excluded.vch_date, debit = excluded.debit, credit = excluded.credit,
        narration = excluded.narration, reference = excluded.reference, items = excluded.items,
        particulars = excluded.particulars,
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

-- check: should show both firms with their print name
select name, print_name, print_show_hsn from public.firms order by sort_order;
