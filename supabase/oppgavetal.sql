-- Køyr etter oppgaver.sql.
create function public.club_task_active_count()
returns bigint language plpgsql stable security definer set search_path = '' as $$
begin
  if auth.uid() is null or not public.is_member() then raise exception 'not_member'; end if;
  return (select count(*) from public.club_tasks where not done);
end $$;

revoke execute on function public.club_task_active_count() from public, anon;
grant execute on function public.club_task_active_count() to authenticated;
