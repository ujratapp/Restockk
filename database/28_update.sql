-- Restockk update 28 (17 Dec 2026): owner switch for the WhatsApp share after an outlet sends an order.
-- settings 'order_whatsapp' = 'off' hides the button; anything else (or no row) shows it.
create or replace function public.order_share_on()
returns boolean language sql stable security definer set search_path = public as $$
  select coalesce((select lower(trim(value)) from settings where key = 'order_whatsapp'), 'on') <> 'off'
$$;
revoke all on function public.order_share_on() from public, anon;
grant execute on function public.order_share_on() to authenticated;
