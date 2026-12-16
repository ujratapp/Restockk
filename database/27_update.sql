-- Restockk update 27 (16 Dec 2026): products with no selling price in Tally are no longer hidden
--  * Outlets now see every product that is switched on (visible) in the Items screen.
--  * Rate on the order: price level of the outlet -> Tally selling price -> rate of the LAST Tally
--    sales bill of that item (same firm, same unit) -> 0 (the store manager types it while packing).
--  * items.bill_rate keeps that last billed rate; it refreshes by itself after every bill sync.

alter table public.items add column if not exists bill_rate numeric(14,2) not null default 0;

create or replace function public.refresh_bill_rates()
returns void language sql security definer set search_path = public as $$
  with l as (
    select e.firm_id, e.vch_date, lower(trim(x->>'name')) n, lower(trim(coalesce(x->>'unit', ''))) u,
           (x->>'rate')::numeric r
      from party_entries e, jsonb_array_elements(e.items) x
     where e.vch_type = 'Sales' and jsonb_typeof(e.items) = 'array'
       and coalesce(x->>'rate', '') ~ '^[0-9.]+$' and (x->>'rate')::numeric > 0
  ), last as (
    select distinct on (firm_id, n, u) firm_id, n, u, r from l order by firm_id, n, u, vch_date desc
  )
  update items i set bill_rate = coalesce((
           select last.r from last
            where last.firm_id = i.firm_id and last.n = lower(trim(i.tally_name))
              and (last.u = '' or last.u = lower(trim(i.unit)))
            limit 1), 0)
   where i.bill_rate is distinct from coalesce((
           select last.r from last
            where last.firm_id = i.firm_id and last.n = lower(trim(i.tally_name))
              and (last.u = '' or last.u = lower(trim(i.unit)))
            limit 1), 0)
$$;
revoke all on function public.refresh_bill_rates() from public, anon, authenticated;

create or replace function public.bill_rates_trg() returns trigger
language plpgsql security definer set search_path = public as $$
begin perform public.refresh_bill_rates(); return null; end $$;

drop trigger if exists party_entries_bill_rates on public.party_entries;
create trigger party_entries_bill_rates after insert or update or delete on public.party_entries
  for each statement execute function public.bill_rates_trg();

-- every product switched on is orderable (no Tally price is no longer a reason to hide it)
create or replace function public.item_orderable(i public.items)
returns boolean language sql stable as $$
  select i.visible and i.firm_id is not null
$$;

create or replace function public.rate_for(p_item uuid, p_party uuid)
returns numeric language sql stable security definer set search_path = public as $$
  select coalesce(
    (select ip.rate from item_prices ip join parties pa on pa.id = p_party
      where ip.item_id = p_item and pa.price_level is not null and ip.level = pa.price_level),
    (select nullif(rate, 0) from items where id = p_item),
    (select nullif(bill_rate, 0) from items where id = p_item), 0)
$$;
revoke all on function public.rate_for(uuid, uuid) from public, anon, authenticated;

select public.refresh_bill_rates();
