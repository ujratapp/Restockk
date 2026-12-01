-- Restockk: why is Zabair Ji's latest bill not made? (read only, changes nothing)
select 'order' as what,
       '#' || o.order_no || ' | ' || o.status || ' | placed ' || to_char(o.placed_at at time zone 'Asia/Kolkata', 'DD Mon HH24:MI')
       || ' | approved ' || coalesce(to_char(o.approved_at at time zone 'Asia/Kolkata', 'DD Mon HH24:MI'), '-') as info
  from orders o join parties p on p.id = o.party_id
 where p.name ilike 'Zabair%' and o.placed_at > now() - interval '1 day'
union all
select 'bill', '#' || o.order_no || ' | ' || coalesce(f.name, '?') || ' | ' || coalesce(oi.status, '') || ' | pushed '
       || coalesce(to_char(oi.pushed_at at time zone 'Asia/Kolkata', 'HH24:MI'), 'NO') || ' | target ' || coalesce(oi.tally_target, '-')
       || ' | vch ' || coalesce(oi.tally_vch_no, '-') || ' | ' || coalesce(oi.error, '')
  from order_invoices oi join orders o on o.id = oi.order_id join parties p on p.id = o.party_id
  left join firms f on f.id = oi.firm_id
 where p.name ilike 'Zabair%' and o.placed_at > now() - interval '1 day'
union all
select 'setting ' || key, left(value, 300) from settings
 where key in ('tally_write', 'bills_request', 'bills_request_done', 'sync_status', 'last_sync', 'sync_request', 'sync_request_done')
union all
select 'now', to_char(now() at time zone 'Asia/Kolkata', 'DD Mon HH24:MI');
