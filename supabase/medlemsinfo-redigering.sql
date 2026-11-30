create or replace function public.member_details_save(
  p_id uuid, p_responsibilities text, p_vest boolean, p_patch boolean, p_key1 boolean, p_key2 boolean
)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if auth.uid() is null or not exists (
    select 1 from public.members
    where id = auth.uid() and status = 'approved' and role in ('President', 'Vice President')
  ) then
    raise exception 'not_allowed';
  end if;
  update public.members
  set responsibilities = btrim(coalesce(p_responsibilities, '')), vest_received = p_vest,
      patch_received = p_patch, key1_received = p_key1, key2_received = p_key2
  where id = p_id and status = 'approved';
  if not found then raise exception 'not_found'; end if;
end $$;

