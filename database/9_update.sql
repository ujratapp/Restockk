-- =====================================================================
-- Restockk database update 9: APP CATEGORIES, CREDIT LIMITS, INVOICES + LEDGER FROM TALLY
-- Run AFTER 8_update.sql. Supabase > SQL Editor > New query > paste all > Run. Safe to run again.
-- =====================================================================

-- ---------- 1. Categories belong to the app (Tally groups are only used for NEW items) ----------
create or replace function public.app_category(p_group text, p_name text default '')
returns text language sql immutable as $$
  with g as (select regexp_replace(lower(trim(coalesce(p_group, ''))), '\s+', ' ', 'g') as g,
                    lower(coalesce(p_name, '')) as n)
  select case
    when n like '%tortilla wrap%' then 'Bakery'
    when g in ('sauce','sauces') then 'Sauces'
    when g in ('spices','spices and sprinklers','spices & sprinklers') then 'Spices & Sprinklers'
    when g = 'primary' and n like '%chil%' then 'Spices & Sprinklers'
    when g in ('machines','machines and equipments','machines & equipment') then 'Machines & Equipment'
    when g = 'bun' then 'Buns & Pizza Base'
    when g = 'floor' then 'Flour & Oil'
    when g = 'promotionals' then 'Promotional Material'
    when g in ('xyz','primary','') then 'Others'
    else trim(p_group) end
  from g
$$;

-- tidy the existing items once (only those still on their Tally group name)
update public.items set category = public.app_category(category, name)
 where regexp_replace(lower(trim(category)), '\s+', ' ', 'g') in
       ('sauce','spices','spices and sprinklers','primary','machines','machines and equipments',
        'bun','floor','promotionals','xyz')
    or (name ilike '%tortilla wrap%' and category <> 'Bakery');
-- charges are not goods: hide from the outlets' shop
update public.items set visible = false
 where name in ('Freight Charges','Transportation Charges');

create or replace function public.tally_sync_firm(p_firm uuid, p_items jsonb, p_parties jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  x jsonb; v_item uuid; v_party uuid; lv text; n_new int := 0; n_upd int := 0; n_par int := 0;
begin
  if not public.is_staff() then raise exception 'Only the store manager can sync'; end if;
  for x in select * from jsonb_array_elements(coalesce(p_items, '[]')) loop
    select id into v_item from items where firm_id = p_firm and tally_name = x->>'name';
    if v_item is null then
      insert into items (firm_id, tally_name, name, category, unit, rate, stock_qty, tally_group,
                         visible, synced_at)
      values (p_firm, x->>'name', x->>'name', public.app_category(x->>'group', x->>'name'),
              coalesce(nullif(x->>'unit', ''), 'Nos'), coalesce((x->>'rate')::numeric, 0),
              coalesce((x->>'stock')::numeric, 0), x->>'group', true, now())
      returning id into v_item;
      n_new := n_new + 1;
    else
      update items set unit = coalesce(nullif(x->>'unit', ''), unit),
                       rate = coalesce((x->>'rate')::numeric, 0),
                       stock_qty = coalesce((x->>'stock')::numeric, 0),
                       tally_group = x->>'group', synced_at = now(), updated_at = now()
       where id = v_item;
      n_upd := n_upd + 1;
    end if;
    delete from item_prices where item_id = v_item;
    for lv in select * from jsonb_object_keys(coalesce(x->'levels', '{}')) loop
      insert into item_prices (item_id, level, rate) values (v_item, lv, (x->'levels'->>lv)::numeric);
    end loop;
  end loop;
  for x in select * from jsonb_array_elements(coalesce(p_parties, '[]')) loop
    select id into v_party from parties where lower(tally_ledger) = lower(x->>'name');
    if v_party is null then
      insert into parties (name, tally_ledger) values (x->>'name', x->>'name') returning id into v_party;
    end if;
    insert into party_balances (party_id, firm_id, outstanding, synced_at)
      values (v_party, p_firm, coalesce((x->>'balance')::numeric, 0), now())
    on conflict (party_id, firm_id) do update set outstanding = excluded.outstanding, synced_at = now();
    n_par := n_par + 1;
  end loop;
  insert into settings (key, value) values ('last_sync', now()::text)
    on conflict (key) do update set value = excluded.value;
  return jsonb_build_object('new_items', n_new, 'updated_items', n_upd, 'parties', n_par);
end $$;

revoke all on function public.tally_sync_firm(uuid, jsonb, jsonb) from public, anon;
grant execute on function public.tally_sync_firm(uuid, jsonb, jsonb) to authenticated;

-- ---------- 2. Credit limit per outlet ----------
alter table public.parties add column if not exists credit_limit numeric(14,2);   -- null = no limit

-- the outlet's own position (for the reminder in the outlet app)
create or replace function public.my_credit()
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'limit', p.credit_limit,
    'outstanding', coalesce((select sum(outstanding) from party_balances b where b.party_id = p.id), 0))
  from parties p where p.id = public.my_party()
$$;
revoke all on function public.my_credit() from public, anon;
grant execute on function public.my_credit() to authenticated;

-- ---------- 3. Invoices / receipts from Tally (outlet ledger) ----------
alter table public.party_entries add column if not exists items jsonb;      -- invoice lines
alter table public.party_entries add column if not exists reference text;

-- p_entries: [{"guid","type","no","date":"YYYY-MM-DD","party","debit","credit","narration","reference",
--              "items":[{"name","qty","unit","rate","amount"}]}]
-- Everything of this firm between p_from and p_to is replaced by what Tally has now
-- (so bills altered or deleted in Tally are corrected here too).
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
                               narration, reference, items, order_id, synced_at)
    values (v_party, p_firm, x->>'guid', coalesce(x->>'type', ''), x->>'no', (x->>'date')::date,
            coalesce((x->>'debit')::numeric, 0), coalesce((x->>'credit')::numeric, 0),
            nullif(x->>'narration', ''), nullif(x->>'reference', ''), x->'items',
            (select id from orders where 'WS-' || order_no = x->>'reference' limit 1), now())
    on conflict (firm_id, tally_guid) do update set
      party_id = excluded.party_id, vch_type = excluded.vch_type, vch_no = excluded.vch_no,
      vch_date = excluded.vch_date, debit = excluded.debit, credit = excluded.credit,
      narration = excluded.narration, reference = excluded.reference, items = excluded.items,
      order_id = coalesce(excluded.order_id, party_entries.order_id), synced_at = now();
    n := n + 1;
  end loop;
  delete from party_entries
   where firm_id = p_firm and vch_date between p_from and p_to and not (tally_guid = any(guids));
  return jsonb_build_object('entries', n, 'skipped', skipped);
end $$;
revoke all on function public.tally_sync_entries(uuid, date, date, jsonb) from public, anon;
grant execute on function public.tally_sync_entries(uuid, date, date, jsonb) to authenticated;
