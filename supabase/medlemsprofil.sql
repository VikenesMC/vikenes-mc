-- Køyr etter medlemsinfo-redigering.sql.
alter table public.members add column profile_text text not null default ''
  check (char_length(profile_text) <= 2000);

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
             'responsibilities', m.responsibilities, 'profile_text', m.profile_text, 'vest_received', m.vest_received,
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

create function public.member_profile_save(
  p_id uuid, p_name text, p_phone text, p_profile_text text, p_responsibilities text,
  p_vest boolean, p_patch boolean, p_key1 boolean, p_key2 boolean
)
returns void language plpgsql security definer set search_path = '' as $$
declare v_phone text;
begin
  -- Gjenbruk den eksisterande tittelsperra og utstyrsredigeringa i same transaksjon.
  perform public.member_details_save(p_id, p_responsibilities, p_vest, p_patch, p_key1, p_key2);
  p_name := regexp_replace(btrim(coalesce(p_name, '')), '[[:space:]]+', ' ', 'g');
  if char_length(p_name) not between 2 and 100 then raise exception 'bad_name'; end if;
  v_phone := public._norm_tlf(p_phone);
  if v_phone <> '' and v_phone !~ '^[0-9]{8}$' then raise exception 'bad_phone'; end if;
  if v_phone <> '' and exists (
    select 1 from public.members where id <> p_id and status <> 'removed' and public._norm_tlf(phone) = v_phone
  ) then raise exception 'phone_exists'; end if;
  update public.members
  set name = p_name, phone = nullif(v_phone, ''), profile_text = btrim(coalesce(p_profile_text, ''))
  where id = p_id;
end $$;

revoke execute on function public.member_profile_save(uuid, text, text, text, text, boolean, boolean, boolean, boolean) from public, anon;
grant execute on function public.member_profile_save(uuid, text, text, text, text, boolean, boolean, boolean, boolean) to authenticated;
