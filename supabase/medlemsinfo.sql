-- Køyr etter styre.sql.
alter table public.members
  add column responsibilities text not null default '' check (char_length(responsibilities) <= 300),
  add column vest_received boolean,
  add column patch_received boolean,
  add column key1_received boolean,
  add column key2_received boolean;

CREATE OR REPLACE FUNCTION public.member_list()
 RETURNS json
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $member_list$
declare
  v_leiar boolean := public._is_member_leader();
begin
  if not public.is_member() then raise exception 'not_member'; end if;
  return coalesce((
    select json_agg(json_build_object(
             'id', m.id, 'name', m.name, 'phone', m.phone, 'role', m.role,
             'status', m.status,
             'responsibilities', m.responsibilities, 'vest_received', m.vest_received,
             'patch_received', m.patch_received, 'key1_received', m.key1_received, 'key2_received', m.key2_received,
             'email', case when v_leiar then m.email end,
             'created_at', m.created_at,
             'change', (select json_build_object('kind', c.kind, 'new_role', c.new_role)
                          from public.member_changes c where c.member_id = m.id and c.status = 'open'
                          order by c.created_at desc limit 1))
           order by array_position(public.member_roles(), m.role), m.name)
    from public.members m
    where m.status = 'approved' or v_leiar
  ), '[]'::json);
end $member_list$;

create function public.member_details_save(
  p_id uuid, p_responsibilities text, p_vest boolean, p_patch boolean, p_key1 boolean, p_key2 boolean
)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if auth.uid() is null or not public.is_member() or not public._is_member_leader() then
    raise exception 'not_allowed';
  end if;
  update public.members
  set responsibilities = btrim(coalesce(p_responsibilities, '')), vest_received = p_vest,
      patch_received = p_patch, key1_received = p_key1, key2_received = p_key2
  where id = p_id and status = 'approved';
  if not found then raise exception 'not_found'; end if;
end $$;

revoke execute on function public.member_details_save(uuid, text, boolean, boolean, boolean, boolean) from public, anon;
grant execute on function public.member_details_save(uuid, text, boolean, boolean, boolean, boolean) to authenticated;

-- Ansvar frå referatet 20.01.2026, berre eintydige treff i medlemsregisteret.
with ansvar(namn, omraade) as (values
  ('andreas fossheim', 'Bygg, Julebordkomité'),
  ('bjørn tore bakke', 'Treff'),
  ('henning åmelfot', 'Kjøkken'),
  ('kjell varpen', 'Verksted, Julebordkomité'),
  ('sjur lillebø', 'Kjøkken'),
  ('stig aamås', 'Brygging')
)
update public.members m set responsibilities = a.omraade
from ansvar a where lower(btrim(m.name)) = a.namn and m.status = 'approved'
  and m.responsibilities = ''
  and (select count(*) from public.members x where lower(btrim(x.name)) = a.namn and x.status = 'approved') = 1;
