-- 22 Dec 2026 · Local supplier slips: unit-aware line check (already applied on Supabase)
-- "200 g" at ₹260/kg = ₹52 is correct; a lone price against a pack size is the line amount.
create or replace function public.ls_unit_factor(u text) returns numeric language sql immutable as $$
  select case when lower(regexp_replace(coalesce(u,''), '[\s\.]', '', 'g')) in ('g','gm','gms','gram','grams','gr','grm','ग्राम','ग्रा','ml','मिली') then 0.001 else 1 end
$$;

create or replace function public.ls_check(p_supplier uuid, p_lines jsonb, p_date date default current_date)
 returns jsonb language plpgsql stable security definer set search_path to 'public'
as $function$
declare out jsonb := '[]'; l jsonb; usual numeric; q numeric; r numeric; a numeric; f text; seen int; fac numeric;
begin
  if not public.is_owner() then raise exception 'Owner only'; end if;
  for l in select * from jsonb_array_elements(coalesce(p_lines, '[]')) loop
    q := nullif(l->>'qty', '')::numeric; r := nullif(l->>'rate', '')::numeric; a := nullif(l->>'amount', '')::numeric;
    fac := ls_unit_factor(l->>'unit');
    select percentile_cont(0.5) within group (order by x.rate), count(*) into usual, seen from (
      select sl.rate from ls_slip_lines sl join ls_slips s on s.id = sl.slip_id
       where s.supplier_id = p_supplier and sl.rate > 0 and s.slip_date <= coalesce(p_date, current_date)
         and ls_key(sl.name) = ls_key(l->>'name')
         and (coalesce(ls_key(sl.unit), '') = coalesce(ls_key(l->>'unit'), '') or ls_key(sl.unit) = '' or ls_key(l->>'unit') = '')
       order by s.slip_date desc, s.created_at desc limit 5) x;
    f := null;
    if q is not null and r is not null and a is not null
       and abs(q * r - a) > greatest(1, abs(a) * 0.01)
       and abs(q * fac * r - a) > greatest(1, abs(a) * 0.01)
       and abs(r - a) > greatest(1, abs(a) * 0.01) then f := 'calc';
    elsif usual is not null and r is not null and r > usual * 1.02 then f := 'rate_up';
    elsif seen = 0 then f := 'new';
    end if;
    out := out || jsonb_build_array(l || jsonb_build_object('usual_rate', round(usual::numeric, 2), 'flag', f));
  end loop;
  return out;
end $function$;

update ls_slip_lines set flag = null
 where flag = 'calc' and qty is not null and rate is not null and amount is not null
   and (abs(qty * ls_unit_factor(unit) * rate - amount) <= greatest(1, abs(amount) * 0.01)
        or abs(rate - amount) <= greatest(1, abs(amount) * 0.01));
update ls_slips s set flags = array_remove(s.flags, 'calc')
 where 'calc' = any(s.flags) and not exists (select 1 from ls_slip_lines l where l.slip_id = s.id and l.flag = 'calc');
