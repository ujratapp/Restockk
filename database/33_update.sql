-- Restockk update 33 (23 Dec 2026): which app version each login's phone / computer is using.
-- Each device reports its version when Restockk opens (from version 60). Only the owner can see the list.
-- Only adds things; older app versions keep working. Safe to run again.

create table if not exists public.app_devices (
  session_id uuid primary key,              -- the sign-in on one device (from the login token)
  user_id uuid not null,
  platform text not null check (platform in ('android','windows')),
  build int not null check (build between 1 and 100000),
  seen_at timestamptz not null default now()
);
alter table public.app_devices enable row level security;   -- only the functions below use it
revoke all on table public.app_devices from public, anon, authenticated;

create or replace function public.app_seen(p_platform text, p_build int)
returns void language plpgsql security definer set search_path = public as $$
declare s uuid := public.my_session();
begin
  if s is null or auth.uid() is null then return; end if;
  delete from app_devices where seen_at < now() - interval '60 days';   -- old sign-ins
  insert into app_devices (session_id, user_id, platform, build, seen_at)
  values (s, auth.uid(), p_platform, p_build, now())
  on conflict (session_id) do update
    set user_id = excluded.user_id, platform = excluded.platform, build = excluded.build, seen_at = now();
end $$;
revoke all on function public.app_seen(text, int) from public, anon;
grant execute on function public.app_seen(text, int) to authenticated;

-- every active login with its devices of the last 60 days (no device: not opened since version 60)
create or replace function public.app_versions_seen()
returns table (user_id uuid, role text, name text, platform text, build int, seen_at timestamptz)
language plpgsql stable security definer set search_path = public as $$
begin
  if not exists (select 1 from profiles p where p.user_id = auth.uid() and p.role = 'admin' and p.active) then
    raise exception 'Only the owner can see this';
  end if;
  return query
    select p.user_id, p.role::text, coalesce(nullif(trim(pa.name), ''), p.name)::text, d.platform, d.build, d.seen_at
      from profiles p
      left join parties pa on pa.id = p.party_id
      left join app_devices d on d.user_id = p.user_id
     where p.active and p.role in ('admin','store','helper','party') and (pa.id is null or pa.active)
     order by p.role, 3, d.seen_at desc;
end $$;
revoke all on function public.app_versions_seen() from public, anon;
grant execute on function public.app_versions_seen() to authenticated;
