-- Køyr etter arrangement-diskusjon-varsel.sql.
create function public.event_discussion_unread_counts()
returns table (event_id bigint, unread_count bigint)
language plpgsql stable security definer set search_path = '' as $$
declare v_member uuid := auth.uid();
begin
  if v_member is null or not public.is_member() then raise exception 'not_member'; end if;
  return query
    select c.event_id, count(*)
    from public.event_comments c
    left join public.event_comment_reads r on r.event_id = c.event_id and r.member_id = v_member
    where c.id > coalesce(r.last_comment_id, 0) and c.author_id is distinct from v_member
    group by c.event_id;
end $$;

revoke execute on function public.event_discussion_unread_counts() from public, anon;
grant execute on function public.event_discussion_unread_counts() to authenticated;
