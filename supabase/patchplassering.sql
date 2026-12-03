-- Køyr etter vest-og-patchtekst.sql. Tomme felt beheld plassen sin.
create or replace function public.member_profile_save_gear(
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
    select coalesce(array_agg(btrim(coalesce(p.label, '')) order by p.pos), '{}') into v_patches
    from unnest(p_patch_texts) with ordinality as p(label, pos);
  end if;

  update public.members
  set vest_year = p_vest_year, patch_texts = coalesce(v_patches, patch_texts)
  where id = p_id;
end $$;
