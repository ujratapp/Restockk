-- Restockk update 12: machine bookings are prepaid. The order can be approved
-- (and so invoiced in Tally and packed) only after the store marks the payment received.

alter table public.orders add column if not exists booking boolean not null default false;
alter table public.orders add column if not exists paid_at timestamptz;
alter table public.orders add column if not exists paid_note text;
alter table public.orders add column if not exists paid_by text;

-- an order becomes a booking when it has a machine line
create or replace function public.trg_order_booking() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if exists (select 1 from items i where i.id = new.item_id and lower(coalesce(i.category, '')) like 'machine%') then
    update orders set booking = true where id = new.order_id and not booking;
  end if;
  return new;
end $$;
drop trigger if exists trg_order_booking on public.order_lines;
create trigger trg_order_booking after insert on public.order_lines
  for each row execute function public.trg_order_booking();

-- no approval (= no Tally bill, no packing) before the payment
create or replace function public.trg_booking_paid() returns trigger
language plpgsql as $$
begin
  if new.booking and new.paid_at is null and new.status = 'approved' and old.status = 'placed' then
    raise exception 'This is a prepaid machine booking. Mark the payment received first.';
  end if;
  return new;
end $$;
drop trigger if exists trg_booking_paid on public.orders;
create trigger trg_booking_paid before update on public.orders
  for each row execute function public.trg_booking_paid();

-- store manager / owner marks the payment (or clears it)
create or replace function public.booking_paid(p_id uuid, p_note text default null, p_paid boolean default true)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.is_staff() then raise exception 'Only the store can mark payments'; end if;
  update orders
     set paid_at = case when p_paid then now() end,
         paid_note = case when p_paid then nullif(trim(p_note), '') end,
         paid_by = case when p_paid then (select name from profiles where user_id = auth.uid()) end
   where id = p_id and booking and status = 'placed';
  if not found then raise exception 'Payment can be changed only before approval'; end if;
end $$;
revoke all on function public.booking_paid(uuid, text, boolean) from public, anon;
grant execute on function public.booking_paid(uuid, text, boolean) to authenticated;
