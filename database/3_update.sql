-- WrapStock database update 3: login names, parties can see firm names on their statement.
-- Run AFTER 2_update.sql. Supabase > SQL Editor > New query > paste > Run. Safe to run again.
alter table public.profiles add column if not exists login text;

drop policy if exists p_firms_read on public.firms;
create policy p_firms_read on public.firms for select to authenticated
  using (public.my_role() in ('admin','store','helper','unit','party'));
