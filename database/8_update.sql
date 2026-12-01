-- =====================================================================
-- Restockk database update 8: tell the manager when a packer marks an item SHORT
-- Run AFTER 7_update.sql. Safe to run again.
-- =====================================================================
alter table public.orders add column if not exists short_count int not null default 0;

create or replace function public.pack_line(p_line uuid, p_packed boolean, p_packed_qty numeric default null)
returns void language plpgsql security definer set search_path = public as $$
declare v_order uuid;
begin
  if public.my_role() not in ('admin','store','helper') then raise exception 'Not allowed'; end if;
  update order_lines l set packed = p_packed,
         packed_qty = case when p_packed_qty is null or p_packed_qty >= l.qty then null else greatest(p_packed_qty, 0) end
    from orders o
   where l.id = p_line and o.id = l.order_id and o.status in ('approved','packed')
  returning l.order_id into v_order;
  if v_order is null then raise exception 'This order can not be packed now'; end if;
  -- number of short items on the order (the manager's screen watches this)
  update orders set short_count = (select count(*) from order_lines where order_id = v_order and packed_qty is not null)
   where id = v_order;
end $$;
revoke all on function public.pack_line(uuid, boolean, numeric) from public, anon;
grant execute on function public.pack_line(uuid, boolean, numeric) to authenticated;

-- keep the count right also when the manager corrects the quantity
create or replace function public.order_short_count() returns trigger
language plpgsql security definer set search_path = public as $$
declare v uuid := coalesce(new.order_id, old.order_id);
begin
  update orders set short_count = (select count(*) from order_lines
                                    where order_id = v and packed_qty is not null and packed_qty < qty)
   where id = v;
  return null;
end $$;
drop trigger if exists trg_order_short_count on public.order_lines;
create trigger trg_order_short_count after insert or update of qty, packed_qty or delete on public.order_lines
  for each row execute function public.order_short_count();
