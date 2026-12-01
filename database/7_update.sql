-- =====================================================================
-- RestOK database update 7: ITEM PHOTOS, PACKING LIST, DISPATCH PHOTOS
-- Run AFTER 6_update.sql. Supabase > SQL Editor > New query > paste all > Run. Safe to run again.
-- =====================================================================

-- ---------- Photos (item pictures + bus number plate / boxes) ----------
-- Public bucket: anyone with the (random) link can see a photo; only store staff can add or change.
insert into storage.buckets (id, name, public) values ('photos', 'photos', true)
  on conflict (id) do update set public = true;
drop policy if exists "rk staff add photos" on storage.objects;
create policy "rk staff add photos" on storage.objects for insert to authenticated
  with check (bucket_id = 'photos' and public.my_role() in ('admin','store','helper'));
drop policy if exists "rk staff change photos" on storage.objects;
create policy "rk staff change photos" on storage.objects for update to authenticated
  using (bucket_id = 'photos' and public.my_role() in ('admin','store','helper'));
drop policy if exists "rk staff delete photos" on storage.objects;
create policy "rk staff delete photos" on storage.objects for delete to authenticated
  using (bucket_id = 'photos' and public.my_role() in ('admin','store','helper'));
drop policy if exists "rk staff read photos" on storage.objects;
create policy "rk staff read photos" on storage.objects for select to authenticated
  using (bucket_id = 'photos');

-- ---------- Packing ----------
alter table public.order_lines add column if not exists packed boolean not null default false;
alter table public.order_lines add column if not exists packed_qty numeric(14,3);   -- less than qty = short
alter table public.orders add column if not exists boxes int;
alter table public.orders add column if not exists plate_photo text;
alter table public.orders add column if not exists boxes_photo text;
alter table public.orders add column if not exists packed_by text;
alter table public.orders add column if not exists dispatched_by text;

-- Packer ticks one item (and says if it was short)
create or replace function public.pack_line(p_line uuid, p_packed boolean, p_packed_qty numeric default null)
returns void language plpgsql security definer set search_path = public as $$
begin
  if public.my_role() not in ('admin','store','helper') then raise exception 'Not allowed'; end if;
  update order_lines l set packed = p_packed,
         packed_qty = case when p_packed_qty is null or p_packed_qty >= l.qty then null else greatest(p_packed_qty, 0) end
    from orders o
   where l.id = p_line and o.id = l.order_id and o.status in ('approved','packed');
  if not found then raise exception 'This order can not be packed now'; end if;
end $$;
revoke all on function public.pack_line(uuid, boolean, numeric) from public, anon;
grant execute on function public.pack_line(uuid, boolean, numeric) to authenticated;

-- Packed, with number of boxes
create or replace function public.mark_packed_boxes(p_id uuid, p_boxes int)
returns void language plpgsql security definer set search_path = public as $$
begin
  if public.my_role() not in ('admin','store','helper') then raise exception 'Not allowed'; end if;
  update orders set status = 'packed', packed_at = coalesce(packed_at, now()),
         boxes = nullif(p_boxes, 0),
         packed_by = (select name from profiles where user_id = auth.uid())
   where id = p_id and status in ('approved','packed');
  if not found then raise exception 'Order is not approved yet'; end if;
end $$;
revoke all on function public.mark_packed_boxes(uuid, int) from public, anon;
grant execute on function public.mark_packed_boxes(uuid, int) to authenticated;

-- Dispatch: bus details + photos. The packer / dispatcher may do it too.
create or replace function public.dispatch_order(p_id uuid, p_bus_name text, p_bus_no text,
  p_driver_phone text, p_departure timestamptz, p_arrival timestamptz, p_note text,
  p_boxes int, p_plate_photo text, p_boxes_photo text)
returns void language plpgsql security definer set search_path = public as $$
begin
  if public.my_role() not in ('admin','store','helper') then raise exception 'Not allowed'; end if;
  update orders set status = 'dispatched', dispatched_at = coalesce(dispatched_at, now()),
         packed_at = coalesce(packed_at, now()),
         bus_name = nullif(trim(p_bus_name), ''), bus_no = nullif(upper(trim(p_bus_no)), ''),
         bus_driver_phone = nullif(trim(p_driver_phone), ''),
         bus_departure = p_departure, bus_arrival = p_arrival,
         dispatch_note = nullif(trim(p_note), ''),
         boxes = coalesce(nullif(p_boxes, 0), boxes),
         plate_photo = coalesce(nullif(p_plate_photo, ''), plate_photo),
         boxes_photo = coalesce(nullif(p_boxes_photo, ''), boxes_photo),
         dispatched_by = (select name from profiles where user_id = auth.uid())
   where id = p_id and status in ('approved','packed','dispatched');
  if not found then raise exception 'Order is not approved yet'; end if;
end $$;
revoke all on function public.dispatch_order(uuid, text, text, text, timestamptz, timestamptz, text, int, text, text) from public, anon;
grant execute on function public.dispatch_order(uuid, text, text, text, timestamptz, timestamptz, text, int, text, text) to authenticated;
