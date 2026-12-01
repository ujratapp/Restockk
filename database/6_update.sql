-- =====================================================================
-- WrapStock database update 6: BILLS INTO TALLY (Stage 3)
-- When the manager approves an order, the store computer makes the Bill of Supply in Tally
-- (one bill per firm). Starts switched OFF; first try it on TEST copies of the companies.
-- Run AFTER 5_update.sql. Supabase > SQL Editor > New query > paste all > Run. Safe to run again.
-- =====================================================================

-- the right sales / purchase ledgers (as found in Tally)
update public.firms set sales_ledger = 'Sales Account' where name = 'Classic Food' and sales_ledger = 'Sales';
update public.firms set sales_ledger = 'Sales A/c' where name = 'Khatri Trading Company' and sales_ledger = 'Sales';
update public.firms set purchase_ledger = 'Purchase A/c' where purchase_ledger = 'Purchase';

-- name of the TEST copy of each company in Tally
alter table public.firms add column if not exists test_company text;
update public.firms set test_company = tally_company || ' TEST' where test_company is null;

-- off / test / live   (who may change it: admin, on the Tally screen)
insert into public.settings (key, value) values ('tally_write', 'off') on conflict (key) do nothing;

-- which Tally the bill went to: test copy or the real company
alter table public.order_invoices add column if not exists tally_target text;

-- ---------- Bills waiting for Tally (read by the store computer) ----------
create or replace function public.tally_invoice_queue(p_target text)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare r jsonb;
begin
  if not public.is_staff() then raise exception 'Only the store can do this'; end if;
  select coalesce(jsonb_agg(q order by q.order_no), '[]') into r from (
    select oi.order_id, oi.firm_id, oi.amount, o.order_no,
           -- a bill made in the TEST copy is made again (new) in the real company
           case when oi.status = 'sent' then 'pending' else oi.status end as status,
           case when oi.tally_target = p_target then oi.tally_guid end as tally_guid,
           to_char(coalesce(o.approved_at, o.placed_at) at time zone 'Asia/Kolkata', 'YYYYMMDD') as bill_date,
           p.tally_ledger as party_ledger, p.name as party_name,
           (select coalesce(jsonb_agg(jsonb_build_object('item', i.tally_name, 'unit', i.unit,
                    'qty', l.qty, 'rate', l.rate, 'amount', l.amount) order by i.tally_name), '[]')
              from order_lines l join items i on i.id = l.item_id
             where l.order_id = oi.order_id and i.firm_id = oi.firm_id and l.qty > 0) as lines
      from order_invoices oi
      join orders o on o.id = oi.order_id
      join parties p on p.id = o.party_id
     where (oi.status = 'pending' and o.status in ('approved','packed','dispatched'))
        or (oi.status = 'cancel' and oi.tally_target = p_target)
        or (p_target = 'live' and oi.status = 'sent' and oi.tally_target = 'test'
            and o.status in ('approved','packed','dispatched'))
  ) q;
  return r;
end $$;
revoke all on function public.tally_invoice_queue(text) from public, anon;
grant execute on function public.tally_invoice_queue(text) to authenticated;

-- ---------- The store computer reports back what Tally said ----------
-- p_status: sent / error / deleted
create or replace function public.tally_invoice_done(p_order uuid, p_firm uuid, p_status text,
  p_target text, p_vch_no text default null, p_guid text default null, p_error text default null)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.is_staff() then raise exception 'Only the store can do this'; end if;
  if p_status = 'deleted' then
    delete from order_invoices where order_id = p_order and firm_id = p_firm and status = 'cancel';
  elsif p_status = 'sent' then
    update order_invoices set status = 'sent', tally_target = p_target, error = null, sent_at = now(),
           tally_vch_no = coalesce(p_vch_no, tally_vch_no), tally_guid = coalesce(p_guid, tally_guid)
     where order_id = p_order and firm_id = p_firm;
  else
    update order_invoices set status = 'error', error = left(coalesce(p_error, 'Tally refused the bill'), 500)
     where order_id = p_order and firm_id = p_firm and status <> 'cancel';
    update order_invoices set error = left(coalesce(p_error, 'Could not delete it in Tally'), 500)
     where order_id = p_order and firm_id = p_firm and status = 'cancel';
  end if;
  update orders set
      tally_status = case
        when not exists (select 1 from order_invoices where order_id = p_order) then 'none'
        when exists (select 1 from order_invoices where order_id = p_order and status = 'error') then 'error'
        when exists (select 1 from order_invoices where order_id = p_order and status in ('pending','cancel')) then 'pending'
        else 'sent' end,
      tally_vch_no = (select string_agg(tally_vch_no, ', ') from order_invoices
                       where order_id = p_order and status = 'sent' and tally_vch_no is not null),
      tally_error = (select string_agg(error, '; ') from order_invoices where order_id = p_order and error is not null),
      tally_sent_at = case when p_status = 'sent' then now() else tally_sent_at end
   where id = p_order;
end $$;
revoke all on function public.tally_invoice_done(uuid, uuid, text, text, text, text, text) from public, anon;
grant execute on function public.tally_invoice_done(uuid, uuid, text, text, text, text, text) to authenticated;

-- "Try again" button on an order
create or replace function public.tally_invoice_retry(p_order uuid)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.is_staff() then raise exception 'Only the store can do this'; end if;
  update order_invoices set status = 'pending', error = null where order_id = p_order and status = 'error';
  update order_invoices set error = null where order_id = p_order and status = 'cancel';
  update orders set tally_status = 'pending', tally_error = null where id = p_order;
end $$;
revoke all on function public.tally_invoice_retry(uuid) from public, anon;
grant execute on function public.tally_invoice_retry(uuid) to authenticated;
