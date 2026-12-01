-- Restockk update 11: Owner "View as" (switch to store / packer / unit / any outlet without logging out)

alter table public.profiles add column if not exists act_role text
  check (act_role is null or act_role in ('store','helper','unit','party'));
alter table public.profiles add column if not exists act_party uuid references public.parties(id) on delete set null;

-- effective role: the owner can act as another role; everyone else = their own role
create or replace function public.my_role() returns text
language sql stable security definer set search_path = public as $$
  select case when role = 'admin' and act_role is not null then act_role else role end
    from public.profiles where user_id = auth.uid() and active
$$;

create or replace function public.my_party() returns uuid
language sql stable security definer set search_path = public as $$
  select case when role = 'admin' and act_role = 'party' then act_party
              when role = 'party' then party_id end
    from public.profiles where user_id = auth.uid() and active
$$;

-- owner switches view (null = back to owner)
create or replace function public.act_as(p_role text, p_party uuid default null)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not exists (select 1 from profiles where user_id = auth.uid() and role = 'admin' and active) then
    raise exception 'Only the owner can switch view';
  end if;
  if p_role is null or p_role = 'admin' then
    update profiles set act_role = null, act_party = null where user_id = auth.uid();
    return;
  end if;
  if p_role not in ('store','helper','unit','party') then
    raise exception 'Unknown role %', p_role;
  end if;
  if p_role = 'party' and not exists (select 1 from parties where id = p_party) then
    raise exception 'Choose an outlet';
  end if;
  update profiles set act_role = p_role,
                      act_party = case when p_role = 'party' then p_party end
   where user_id = auth.uid();
end $$;
revoke all on function public.act_as(text, uuid) from public, anon;
grant execute on function public.act_as(text, uuid) to authenticated;

create or replace function public.whoami()
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'role', case when p.role = 'admin' and p.act_role is not null then p.act_role else p.role end,
    'real_role', p.role,
    'acting', (p.role = 'admin' and p.act_role is not null),
    'name', p.name,
    'party_id', case when p.role = 'admin' and p.act_role = 'party' then p.act_party else p.party_id end,
    'party_name', pa.name, 'active', p.active,
    'must_change', coalesce(p.must_change, false),
    'has_admin', exists (select 1 from profiles where role = 'admin'))
    from (select auth.uid() as uid) u
    left join profiles p on p.user_id = u.uid
    left join parties pa on pa.id = case when p.role = 'admin' and p.act_role = 'party' then p.act_party else p.party_id end
$$;
revoke all on function public.whoami() from public, anon;
grant execute on function public.whoami() to authenticated;

-- outlet list for the owner's "View as" picker (works while viewing as an outlet too)
create or replace function public.act_parties()
returns table(id uuid, name text) language sql stable security definer set search_path = public as $$
  select pa.id, pa.name from parties pa
   where exists (select 1 from profiles where user_id = auth.uid() and role = 'admin' and active)
   order by pa.name
$$;
revoke all on function public.act_parties() from public, anon;
grant execute on function public.act_parties() to authenticated;
