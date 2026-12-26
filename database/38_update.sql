-- Restockk database update 38: suppliers' outstanding from Tally (Sundry Creditors), for Workship (owner only)
create table if not exists public.supplier_balances (
  firm_id uuid not null references public.firms(id) on delete cascade,
  name text not null,
  tally_group text,
  outstanding numeric not null default 0,   -- + = we owe the supplier
  synced_at timestamptz not null default now(),
  primary key (firm_id, name)
);
alter table public.supplier_balances enable row level security;
drop policy if exists p_read on public.supplier_balances;
create policy p_read on public.supplier_balances for select to authenticated using (public.my_role() = 'admin');

-- the store PC saves the list (whole list per firm, so suppliers removed in Tally go away)
create or replace function public.tally_set_creditors(p_firm uuid, p_rows jsonb)
returns int language plpgsql security definer set search_path = public as $$
declare n int;
begin
  if not public.is_staff() then raise exception 'Only the store computer can save this'; end if;
  delete from supplier_balances where firm_id = p_firm;
  insert into supplier_balances (firm_id, name, tally_group, outstanding, synced_at)
  select p_firm, trim(r->>'name'), r->>'group', coalesce((r->>'balance')::numeric, 0), now()
    from jsonb_array_elements(coalesce(p_rows, '[]')) r
   where trim(coalesce(r->>'name', '')) <> ''
  on conflict (firm_id, name) do update set outstanding = excluded.outstanding, tally_group = excluded.tally_group,
                                            synced_at = now();
  get diagnostics n = row_count;
  return n;
end $$;
grant execute on function public.tally_set_creditors(uuid, jsonb) to authenticated;
