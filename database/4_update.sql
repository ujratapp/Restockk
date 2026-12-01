-- WrapStock database update 4: app updates (publish from the computer app, every app updates itself).
-- Run AFTER 3_update.sql. Supabase > SQL Editor > New query > paste > Run. Safe to run again.
create table if not exists public.app_versions (
  id bigserial primary key,
  platform text not null check (platform in ('windows', 'android')),
  version text not null,
  build int not null,
  url text not null,
  notes text,
  required boolean not null default false,
  created_at timestamptz not null default now(),
  unique (platform, build)
);
alter table public.app_versions enable row level security;
grant select on public.app_versions to anon, authenticated;
grant insert, update, delete on public.app_versions to authenticated;
grant usage, select on sequence public.app_versions_id_seq to authenticated;
drop policy if exists p_versions_read on public.app_versions;
create policy p_versions_read on public.app_versions for select to anon, authenticated using (true);
drop policy if exists p_versions_write on public.app_versions;
create policy p_versions_write on public.app_versions for all to authenticated
  using (public.my_role() = 'admin') with check (public.my_role() = 'admin');

-- Public folder for the update files (anyone with the link can download; only the owner uploads)
insert into storage.buckets (id, name, public) values ('releases', 'releases', true)
on conflict (id) do update set public = true;
drop policy if exists "ws owner reads releases" on storage.objects;
create policy "ws owner reads releases" on storage.objects for select to authenticated
  using (bucket_id = 'releases' and public.my_role() = 'admin');
drop policy if exists "ws owner uploads releases" on storage.objects;
create policy "ws owner uploads releases" on storage.objects for insert to authenticated
  with check (bucket_id = 'releases' and public.my_role() = 'admin');
drop policy if exists "ws owner updates releases" on storage.objects;
create policy "ws owner updates releases" on storage.objects for update to authenticated
  using (bucket_id = 'releases' and public.my_role() = 'admin');
drop policy if exists "ws owner deletes releases" on storage.objects;
create policy "ws owner deletes releases" on storage.objects for delete to authenticated
  using (bucket_id = 'releases' and public.my_role() = 'admin');
