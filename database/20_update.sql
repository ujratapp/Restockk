-- Restockk update 20 (27 Nov 2026): bills show in the outlet app right after "Push to invoice"
--  The store PC makes the bills in Tally within ~30 seconds of the push, reads JUST those bills back
--  and saves them here (add / update only; nothing else is removed).
-- Run in Supabase: SQL Editor -> paste ALL of this -> Run. Safe to run again.

create or replace function public.tally_add_entries(p_firm uuid, p_entries jsonb, p_test boolean default false)
returns jsonb language plpgsql security definer set search_path = public as $$
declare x jsonb; v_party uuid; n int := 0;
begin
  if not public.is_staff() then raise exception 'Only the store manager can sync'; end if;
  for x in select * from jsonb_array_elements(coalesce(p_entries, '[]')) loop
    if p_test then
      -- TEST bills: only for outlets that see TEST bills in the app
      select id into v_party from parties where test_bills and lower(tally_ledger) = lower(x->>'party');
      if v_party is null then continue; end if;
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
    else
      select id into v_party from parties where lower(tally_ledger) = lower(x->>'party');
      if v_party is null then continue; end if;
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
    end if;
    n := n + 1;
  end loop;
  return jsonb_build_object('entries', n);
end $$;
revoke all on function public.tally_add_entries(uuid, jsonb, boolean) from public, anon;
grant execute on function public.tally_add_entries(uuid, jsonb, boolean) to authenticated;

-- check: should show 1
select count(*) as add_entries_ready from pg_proc where proname = 'tally_add_entries';
