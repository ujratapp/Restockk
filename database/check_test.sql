-- Restockk: check TEST bills (read only, changes nothing). One line per fact.
select 'test outlet' as what, name || '  |  ledger: ' || coalesce(tally_ledger, '-') as info from parties where test_bills
union all
select 'TEST bills saved', count(*)::text from party_entries_test
union all
select 'setting ' || key, left(value, 500) from settings
 where key in ('last_sync', 'tally_report') or key like 'test_entries_upto%' or key like 'entries_fail%'
union all
select 'order 1008 bill', coalesce(f.name, '?') || ' | ' || coalesce(oi.status, '') || ' | ' || coalesce(oi.tally_target, '')
       || ' | vch ' || coalesce(oi.tally_vch_no, '-') || ' | ' || coalesce(oi.error, '')
  from order_invoices oi join orders o on o.id = oi.order_id left join firms f on f.id = oi.firm_id
 where o.order_no = 1008
union all
select 'firm', name || ' | real: ' || tally_company || ' | test: ' || coalesce(test_company, '-') from firms;
