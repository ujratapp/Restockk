-- Restockk database update 37: an item renamed in Tally is the SAME item in Restockk
-- (matched by Tally's GUID): its photo, Hindi name, box, outlets, orders all stay with it.
alter table public.items add column if not exists tally_guid text;
create unique index if not exists items_firm_guid on public.items (firm_id, tally_guid) where tally_guid is not null and tally_guid <> '';

create or replace function public.tally_sync_firm(p_firm uuid, p_items jsonb, p_parties jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  x jsonb; v_item uuid; v_party uuid; lv text; n_new int := 0; n_upd int := 0; n_par int := 0; n_ren int := 0;
  tw record; v_guid text; v_name text; v_old text; v_clash uuid;
begin
  if not public.is_staff() then raise exception 'Only the store manager can sync'; end if;
  for x in select * from jsonb_array_elements(coalesce(p_items, '[]')) loop
    v_name := x->>'name';
    v_guid := nullif(trim(coalesce(x->>'guid', '')), '');
    v_item := null;
    -- 1. same Tally item (GUID), even if the accountant renamed it
    if v_guid is not null then
      select id, tally_name into v_item, v_old from items where firm_id = p_firm and tally_guid = v_guid;
      if v_item is not null and v_old is distinct from v_name then
        -- renamed in Tally. A row already made under the new name (before GUIDs) steps aside:
        select id into v_clash from items where firm_id = p_firm and tally_name = v_name and id <> v_item;
        if v_clash is not null then
          update items set tally_name = tally_name || ' [old copy ' || left(v_clash::text, 4) || ']',
                           visible = false, stock_qty = 0, tally_guid = null
           where id = v_clash;
        end if;
        update items set tally_name = v_name,
                         -- the outlet name follows only if it was never changed in Restockk
                         name = case when name = v_old then v_name else name end
         where id = v_item;
        n_ren := n_ren + 1;
      end if;
    end if;
    -- 2. by Tally name (first sync after this update, or Tally without GUID)
    if v_item is null then
      select id into v_item from items where firm_id = p_firm and tally_name = v_name;
      if v_item is not null and v_guid is not null then
        update items set tally_guid = v_guid where id = v_item and tally_guid is null;
      end if;
    end if;
    if v_item is null then
      select t.name, t.outlet_unit, t.category, t.image_url, t.visible, t.on_request, t.sort_order, t.only_parties
        into tw
        from items t
       where t.firm_id is distinct from p_firm
         and lower(regexp_replace(trim(t.tally_name), '\s+', ' ', 'g'))
           = lower(regexp_replace(trim(v_name), '\s+', ' ', 'g'))
       order by t.updated_at desc
       limit 1;
      if found then
        insert into items (firm_id, tally_name, tally_guid, name, category, unit, rate, stock_qty, tally_group,
                           visible, on_request, image_url, sort_order, outlet_unit, only_parties, synced_at)
        values (p_firm, v_name, v_guid, tw.name, tw.category,
                coalesce(nullif(x->>'unit', ''), 'Nos'), coalesce((x->>'rate')::numeric, 0),
                coalesce((x->>'stock')::numeric, 0), x->>'group', tw.visible, tw.on_request,
                tw.image_url, tw.sort_order, tw.outlet_unit, tw.only_parties, now())
        returning id into v_item;
      else
        insert into items (firm_id, tally_name, tally_guid, name, category, unit, rate, stock_qty, tally_group,
                           visible, synced_at)
        values (p_firm, v_name, v_guid, v_name, public.app_category(x->>'group', v_name),
                coalesce(nullif(x->>'unit', ''), 'Nos'), coalesce((x->>'rate')::numeric, 0),
                coalesce((x->>'stock')::numeric, 0), x->>'group', true, now())
        returning id into v_item;
      end if;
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
  return jsonb_build_object('new_items', n_new, 'updated_items', n_upd, 'parties', n_par, 'renamed', n_ren);
end $$;
