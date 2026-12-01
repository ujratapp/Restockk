-- Restockk update 14: Manufacturing unit (spices). OWNER ONLY (recipes are secret).
-- Finished spices are "bought" by the store firm from "Classic Foods Manufacturing Unit"
-- at a fixed price -> Purchase bill in Tally (TEST / REAL like the sales bills).

-- the real owner (also while "viewing as" someone else)
create or replace function public.is_owner() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from profiles where user_id = auth.uid() and role = 'admin' and active)
$$;
grant execute on function public.is_owner() to authenticated;

-- every unit table: owner only
do $$
declare t text;
begin
  foreach t in array array['unit_materials','unit_receipts','unit_products','unit_recipes',
                           'unit_batches','unit_batch_inputs','unit_transfers'] loop
    execute format('drop policy if exists p_unit on public.%I', t);
    execute format('drop policy if exists p_transfers_unit on public.%I', t);
    execute format('drop policy if exists p_transfers_store on public.%I', t);
    execute format('drop policy if exists p_transfers_store_upd on public.%I', t);
    execute format($p$create policy p_unit on public.%I for all to authenticated
                     using (public.is_owner()) with check (public.is_owner())$p$, t);
  end loop;
end $$;
drop view if exists public.store_transfers;

-- purchase bill details per firm
alter table public.firms add column if not exists purchase_type text not null default 'Purchase';
alter table public.firms add column if not exists purchase_ledger text not null default 'Purchase A/c';
insert into public.settings (key, value) values ('tally_unit_party', 'Classic Foods Manufacturing Unit')
  on conflict (key) do update set value = 'Classic Foods Manufacturing Unit'
  where public.settings.value is null or public.settings.value in ('', 'Manufacturing Unit');

-- one "send to store" can have several spices = one purchase bill
alter table public.unit_transfers add column if not exists group_id uuid;
alter table public.unit_transfers add column if not exists tally_target text;
alter table public.unit_transfers add column if not exists tally_guid text;
update public.unit_transfers set group_id = id where group_id is null;
alter table public.unit_transfers drop constraint if exists unit_transfers_tally_status_check;
alter table public.unit_transfers add constraint unit_transfers_tally_status_check
  check (tally_status in ('pending','sent','error','none'));

-- ---------- unit actions (owner only) ----------
create or replace function public.unit_receive(p_material uuid, p_qty numeric, p_rate numeric,
  p_date date, p_supplier text, p_bill text, p_note text)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.is_owner() then raise exception 'Not allowed'; end if;
  if p_qty is null or p_qty <= 0 then raise exception 'Enter the quantity'; end if;
  insert into unit_receipts (material_id, received_on, supplier, qty, rate, bill_no, note)
    values (p_material, coalesce(p_date, current_date), nullif(trim(p_supplier),''), p_qty,
            coalesce(p_rate, 0), nullif(trim(p_bill),''), nullif(trim(p_note),''));
  update unit_materials
     set avg_rate = case when greatest(stock_qty,0) + p_qty > 0 and coalesce(p_rate,0) > 0
                         then round((greatest(stock_qty,0) * avg_rate + p_qty * p_rate) / (greatest(stock_qty,0) + p_qty), 2)
                         else avg_rate end,
         stock_qty = stock_qty + p_qty
   where id = p_material;
end $$;

create or replace function public.unit_make_batch(p_product uuid, p_qty numeric, p_date date,
  p_inputs jsonb, p_note text)
returns int language plpgsql security definer set search_path = public as $$
declare v_batch uuid; v_no int; l jsonb;
begin
  if not public.is_owner() then raise exception 'Not allowed'; end if;
  if p_qty is null or p_qty <= 0 then raise exception 'Enter the quantity made'; end if;
  insert into unit_batches (product_id, made_on, qty, note)
    values (p_product, coalesce(p_date, current_date), p_qty, nullif(trim(p_note),''))
    returning id, batch_no into v_batch, v_no;
  for l in select * from jsonb_array_elements(coalesce(p_inputs, '[]')) loop
    if coalesce((l->>'qty')::numeric, 0) > 0 then
      insert into unit_batch_inputs (batch_id, material_id, qty)
        values (v_batch, (l->>'material_id')::uuid, (l->>'qty')::numeric);
      update unit_materials set stock_qty = stock_qty - (l->>'qty')::numeric
       where id = (l->>'material_id')::uuid;
    end if;
  end loop;
  update unit_products set stock_qty = stock_qty + p_qty where id = p_product;
  return v_no;
end $$;

-- undo a batch made by mistake (materials go back)
create or replace function public.unit_delete_batch(p_batch uuid)
returns void language plpgsql security definer set search_path = public as $$
declare b record;
begin
  if not public.is_owner() then raise exception 'Not allowed'; end if;
  select * into b from unit_batches where id = p_batch;
  if not found then raise exception 'Batch not found'; end if;
  update unit_materials m set stock_qty = m.stock_qty + i.qty
    from unit_batch_inputs i where i.batch_id = p_batch and m.id = i.material_id;
  update unit_products set stock_qty = stock_qty - b.qty where id = b.product_id;
  delete from unit_batches where id = p_batch;
end $$;

-- send spices to the store: p_lines = [{"product_id": "...", "qty": 5, "rate": 650}]
-- lines of the same store firm = one purchase bill
create or replace function public.unit_send(p_lines jsonb, p_date date, p_note text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare l jsonb; p record; v_group uuid; v_firm uuid; groups jsonb := '{}'; nos int[] := '{}'; v_no int;
begin
  if not public.is_owner() then raise exception 'Not allowed'; end if;
  for l in select * from jsonb_array_elements(coalesce(p_lines, '[]')) loop
    if coalesce((l->>'qty')::numeric, 0) <= 0 then continue; end if;
    select up.*, i.firm_id into p from unit_products up left join items i on i.id = up.item_id
     where up.id = (l->>'product_id')::uuid for update of up;
    if not found then raise exception 'Spice not found'; end if;
    if p.item_id is null then raise exception '"%" is not linked to a store item yet (Setup)', p.name; end if;
    if (l->>'qty')::numeric > p.stock_qty then
      raise exception 'Only % % of "%" made', p.stock_qty, p.unit, p.name;
    end if;
    if coalesce(nullif((l->>'rate')::numeric, 0), p.transfer_rate, 0) <= 0 then
      raise exception 'Set the price for "%"', p.name;
    end if;
    v_firm := p.firm_id;
    if groups ? v_firm::text then v_group := (groups->>v_firm::text)::uuid;
    else v_group := gen_random_uuid(); groups := groups || jsonb_build_object(v_firm::text, v_group);
    end if;
    insert into unit_transfers (product_id, sent_on, qty, rate, note, group_id)
      values (p.id, coalesce(p_date, current_date), (l->>'qty')::numeric,
              coalesce(nullif((l->>'rate')::numeric, 0), p.transfer_rate), nullif(trim(p_note),''), v_group)
      returning transfer_no into v_no;
    nos := nos || v_no;
    update unit_products set stock_qty = stock_qty - (l->>'qty')::numeric where id = p.id;
  end loop;
  if cardinality(nos) = 0 then raise exception 'Enter at least one quantity'; end if;
  return jsonb_build_object('numbers', to_jsonb(nos), 'bills', (select count(*) from jsonb_object_keys(groups)));
end $$;

-- cancel a sending (only before it went to Tally)
create or replace function public.unit_cancel_send(p_group uuid)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.is_owner() then raise exception 'Not allowed'; end if;
  if exists (select 1 from unit_transfers where group_id = p_group and tally_status = 'sent') then
    raise exception 'Already in Tally. Delete it in Tally first.';
  end if;
  update unit_products up set stock_qty = up.stock_qty + t.qty
    from unit_transfers t where t.group_id = p_group and up.id = t.product_id;
  delete from unit_transfers where group_id = p_group;
end $$;

-- ---------- for the store PC's Tally sync (no recipes, only what the bill needs) ----------
create or replace function public.unit_purchase_queue(p_target text)
returns jsonb language sql stable security definer set search_path = public as $$
  select case when not public.is_staff() then '[]'::jsonb else coalesce(jsonb_agg(g order by g->>'no'), '[]'::jsonb) end
  from (
    select jsonb_build_object(
      'group_id', t.group_id,
      'no', min(t.transfer_no),
      'firm_id', min(i.firm_id::text),
      'bill_date', to_char(min(t.sent_on), 'YYYYMMDD'),
      'party_ledger', (select value from settings where key = 'tally_unit_party'),
      'lines', jsonb_agg(jsonb_build_object('item', i.tally_name, 'unit', i.unit, 'qty', t.qty,
                                            'rate', t.rate, 'amount', t.amount) order by i.tally_name)
    ) as g
    from unit_transfers t
    join unit_products up on up.id = t.product_id
    join items i on i.id = up.item_id
    where t.tally_status = 'pending'
    group by t.group_id
  ) x
$$;
revoke all on function public.unit_purchase_queue(text) from public, anon;
grant execute on function public.unit_purchase_queue(text) to authenticated;

create or replace function public.unit_purchase_done(p_group uuid, p_status text, p_target text,
  p_vch_no text, p_guid text, p_error text)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.is_staff() then raise exception 'Not allowed'; end if;
  update unit_transfers
     set tally_status = case when p_status = 'sent' then 'sent' else 'error' end,
         tally_target = p_target, tally_vch_no = p_vch_no, tally_guid = coalesce(p_guid, tally_guid),
         tally_error = case when p_status = 'sent' then null else p_error end
   where group_id = p_group;
end $$;
revoke all on function public.unit_purchase_done(uuid, text, text, text, text, text) from public, anon;
grant execute on function public.unit_purchase_done(uuid, text, text, text, text, text) to authenticated;

-- owner: try a bill with a problem again
create or replace function public.unit_purchase_retry(p_group uuid)
returns void language sql security definer set search_path = public as $$
  update unit_transfers set tally_status = 'pending', tally_error = null
   where group_id = p_group and tally_status = 'error' and public.is_owner();
$$;
grant execute on function public.unit_purchase_retry(uuid) to authenticated;

grant execute on function public.unit_receive(uuid, numeric, numeric, date, text, text, text),
  public.unit_make_batch(uuid, numeric, date, jsonb, text), public.unit_delete_batch(uuid),
  public.unit_send(jsonb, date, text), public.unit_cancel_send(uuid) to authenticated;
revoke all on function public.unit_delete_batch(uuid), public.unit_send(jsonb, date, text),
  public.unit_cancel_send(uuid) from public, anon;
