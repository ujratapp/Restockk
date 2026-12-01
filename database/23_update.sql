-- Restockk update 23 (27 Nov 2026): "View as" is per DEVICE, not per login
--  Before: the owner's "View as" choice was saved on the login, so every phone / PC signed in with the
--  same login switched together. Now each sign-in (each device) keeps its own choice.
-- Run in Supabase: SQL Editor -> paste ALL of this -> Run. Safe to run again.

create table if not exists public.view_as (
  session_id uuid primary key,              -- the sign-in on one device (from the login token)
  user_id uuid not null,
  act_role text check (act_role in ('store','helper','unit','party')),
  act_party uuid references public.parties(id) on delete cascade,
  at timestamptz not null default now()
);
alter table public.view_as enable row level security;   -- only the functions below use it

-- this device's sign-in
create or replace function public.my_session() returns uuid
language sql stable as $$
  select nullif(coalesce(auth.jwt()->>'session_id', ''), '')::uuid
$$;

-- effective role: the owner can act as another role ON THIS DEVICE; everyone else = their own role
create or replace function public.my_role() returns text
language sql stable security definer set search_path = public as $$
  select case when p.role = 'admin' and v.act_role is not null then v.act_role else p.role end
    from public.profiles p
    left join public.view_as v on v.session_id = public.my_session() and v.user_id = p.user_id
   where p.user_id = auth.uid() and p.active
$$;

create or replace function public.my_party() returns uuid
language sql stable security definer set search_path = public as $$
  select case when p.role = 'admin' and v.act_role = 'party' then v.act_party
              when p.role = 'party' then p.party_id end
    from public.profiles p
    left join public.view_as v on v.session_id = public.my_session() and v.user_id = p.user_id
   where p.user_id = auth.uid() and p.active
$$;

-- owner switches view on this device (null = back to owner)
create or replace function public.act_as(p_role text, p_party uuid default null)
returns void language plpgsql security definer set search_path = public as $$
declare s uuid := public.my_session();
begin
  if not exists (select 1 from profiles where user_id = auth.uid() and role = 'admin' and active) then
    raise exception 'Only the owner can switch view';
  end if;
  delete from view_as where at < now() - interval '60 days';   -- old sign-ins
  if p_role is null or p_role = 'admin' then
    delete from view_as where session_id = s;
    return;
  end if;
  if p_role not in ('store','helper','unit','party') then
    raise exception 'Unknown role %', p_role;
  end if;
  if p_role = 'party' and not exists (select 1 from parties where id = p_party) then
    raise exception 'Choose an outlet';
  end if;
  if s is null then raise exception 'Please log out and log in again, then try once more.'; end if;
  insert into view_as (session_id, user_id, act_role, act_party, at)
  values (s, auth.uid(), p_role, case when p_role = 'party' then p_party end, now())
  on conflict (session_id) do update
    set act_role = excluded.act_role, act_party = excluded.act_party, user_id = excluded.user_id, at = now();
end $$;
revoke all on function public.act_as(text, uuid) from public, anon;
grant execute on function public.act_as(text, uuid) to authenticated;

create or replace function public.whoami()
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'role', case when p.role = 'admin' and v.act_role is not null then v.act_role else p.role end,
    'real_role', p.role,
    'acting', (p.role = 'admin' and v.act_role is not null),
    'name', p.name,
    'party_id', case when p.role = 'admin' and v.act_role = 'party' then v.act_party else p.party_id end,
    'party_name', pa.name, 'active', p.active,
    'must_change', coalesce(p.must_change, false),
    'has_admin', exists (select 1 from profiles where role = 'admin'))
    from (select auth.uid() as uid) u
    left join profiles p on p.user_id = u.uid
    left join view_as v on v.session_id = public.my_session() and v.user_id = p.user_id
    left join parties pa on pa.id = case when p.role = 'admin' and v.act_role = 'party' then v.act_party else p.party_id end
$$;
revoke all on function public.whoami() from public, anon;
grant execute on function public.whoami() to authenticated;

-- the old shared setting is no longer used: every device starts as Owner
update public.profiles set act_role = null, act_party = null where act_role is not null or act_party is not null;

-- check: should show 1
select count(*) as per_device_ready from pg_proc where proname = 'my_session';
