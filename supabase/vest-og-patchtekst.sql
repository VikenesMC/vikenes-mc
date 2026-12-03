-- Køyr etter medlemsprofil.sql.
alter table public.members
  add column vest_year integer check (vest_year between 1900 and 9999),
  add column patch_texts text[] not null default '{}' check (cardinality(patch_texts) <= 6);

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
             'patch_received', m.patch_received, 'vest_year', m.vest_year, 'patch_texts', m.patch_texts, 'key1_received', m.key1_received, 'key2_received', m.key2_received,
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

create function public.member_profile_save_gear(
  p_id uuid, p_name text, p_phone text, p_profile_text text, p_responsibilities text,
  p_vest boolean, p_patch boolean, p_key1 boolean, p_key2 boolean,
  p_vest_year integer, p_patch_texts text[] default null
)
returns void language plpgsql security definer set search_path = '' as $$
declare v_patches text[];
begin
  perform public.member_profile_save(p_id, p_name, p_phone, p_profile_text, p_responsibilities,
    case when p_vest_year is not null then true else p_vest end, p_patch, p_key1, p_key2);
  if p_vest_year is not null and p_vest_year not between 1900 and extract(year from current_date)::integer
    then raise exception 'bad_vest_year'; end if;
  if p_patch_texts is not null then
    if not exists (select 1 from public.members where id = auth.uid() and status = 'approved' and role = 'President')
      then raise exception 'patch_president_only'; end if;
    if cardinality(p_patch_texts) > 6 or exists (
      select 1 from unnest(p_patch_texts) as p(label) where char_length(btrim(p.label)) > 100
    ) then raise exception 'bad_patch_texts'; end if;
    select coalesce(array_agg(btrim(p.label) order by p.pos), '{}') into v_patches
    from unnest(p_patch_texts) with ordinality as p(label, pos) where btrim(p.label) <> '';
  end if;

  update public.members
  set vest_year = p_vest_year, patch_texts = coalesce(v_patches, patch_texts)
  where id = p_id;
end $$;

revoke execute on function public.member_profile_save_gear(uuid, text, text, text, text, boolean, boolean, boolean, boolean, integer, text[]) from public, anon;
grant execute on function public.member_profile_save_gear(uuid, text, text, text, text, boolean, boolean, boolean, boolean, integer, text[]) to authenticated;
