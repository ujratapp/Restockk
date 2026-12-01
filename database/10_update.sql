-- Restockk update 10: first-login password change, owner can reset passwords, default credit limit 50,000

-- 1) "must change password" flag
alter table public.profiles add column if not exists must_change boolean not null default false;

create or replace function public.whoami()
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object('role', p.role, 'name', p.name, 'party_id', p.party_id,
                            'party_name', pa.name, 'active', p.active,
                            'must_change', coalesce(p.must_change, false),
                            'has_admin', exists (select 1 from profiles where role = 'admin'))
    from (select auth.uid() as uid) u
    left join profiles p on p.user_id = u.uid
    left join parties pa on pa.id = p.party_id
$$;
revoke all on function public.whoami() from public, anon;
grant execute on function public.whoami() to authenticated;

-- called by the app after the user sets their own new password
create or replace function public.password_changed()
returns void language sql security definer set search_path = public as $$
  update profiles set must_change = false where user_id = auth.uid();
$$;
revoke all on function public.password_changed() from public, anon;
grant execute on function public.password_changed() to authenticated;

-- 2) Owner resets someone's password (they must change it at next login)
create or replace function public.admin_reset_password(p_user uuid, p_password text)
returns void language plpgsql security definer set search_path = public, extensions as $$
begin
  if coalesce(public.my_role(), '') <> 'admin' then
    raise exception 'Only the owner can reset passwords';
  end if;
  if p_password is null or length(p_password) < 6 then
    raise exception 'Password must be at least 6 characters';
  end if;
  if not exists (select 1 from profiles where user_id = p_user) then
    raise exception 'Login not found';
  end if;
  update auth.users
     set encrypted_password = extensions.crypt(p_password, extensions.gen_salt('bf')),
         updated_at = now()
   where id = p_user;
  update profiles set must_change = true where user_id = p_user and user_id <> auth.uid();
end $$;
revoke all on function public.admin_reset_password(uuid, text) from public, anon;
grant execute on function public.admin_reset_password(uuid, text) to authenticated;

-- 3) Default credit limit 50,000 (owner can change each outlet later)
alter table public.parties alter column credit_limit set default 50000;
update public.parties set credit_limit = 50000 where credit_limit is null or credit_limit = 0;
