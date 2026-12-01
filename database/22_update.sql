-- Restockk update 22 (27 Nov 2026): "My usual" also counts the outlet's bills from Tally
--  Each outlet's most-bought products go on top of its shop from day one: Restockk orders (last 120 days)
--  plus its bills read from Tally (bills that came from a Restockk order are counted only once).
-- Run in Supabase: SQL Editor -> paste ALL of this -> Run. Safe to run again.

create or replace function public.my_usual()
returns table (product text, times int, last_at timestamptz)
language sql stable security definer set search_path = public as $$
  with hits as (
    -- Restockk orders
    select public.item_group(i.name, i.unit) as product, 'o' || o.id::text as k, o.placed_at as at
      from orders o
      join order_lines l on l.order_id = o.id
      join items i on i.id = l.item_id
     where o.party_id = public.my_party()
       and o.status not in ('rejected','cancelled')
       and coalesce(o.booking, false) = false
       and o.placed_at > now() - interval '120 days'
    union all
    -- bills from Tally (real and TEST), not already counted as a Restockk order
    select public.item_group(i.name, i.unit), 'b' || e.id::text, e.vch_date::timestamptz
      from (select id, vch_date, items, order_id from party_entries
             where party_id = public.my_party() and vch_date > current_date - 120
            union all
            select id, vch_date, items, order_id from party_entries_test
             where party_id = public.my_party() and vch_date > current_date - 120) e
      cross join lateral jsonb_array_elements(case when jsonb_typeof(e.items) = 'array' then e.items else '[]'::jsonb end) x
      join items i on lower(i.tally_name) = lower(x->>'name')
     where e.order_id is null
       and coalesce(x->>'charge', 'false') <> 'true'
  )
  select product, count(distinct k)::int as times, max(at) as last_at
    from hits
   where product <> ''
   group by product
$$;
revoke all on function public.my_usual() from public, anon;
grant execute on function public.my_usual() to authenticated;

-- check: should show 1
select count(*) as usual_ready from pg_proc where proname = 'my_usual';
