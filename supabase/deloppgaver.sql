-- Køyr etter oppgaver.sql.
alter table public.club_tasks add column parent_id bigint references public.club_tasks(id) on delete restrict;
create index club_tasks_parent_idx on public.club_tasks(parent_id);

create or replace function public.club_tasks_data()
returns json language plpgsql stable security definer set search_path = '' as $$
declare v_uid uuid := auth.uid(); v_leiar boolean;
begin
  if v_uid is null or not public.is_member() then raise exception 'not_member'; end if;
  v_leiar := public._club_task_leader();
  return json_build_object(
    'members', coalesce((select json_agg(json_build_object('id', id, 'name', name) order by name)
      from public.members where status = 'approved'), '[]'::json),
    'tasks', coalesce((select json_agg(json_build_object(
      'id', t.id, 'parent_id', t.parent_id, 'title', t.title, 'description', t.description, 'done', t.done,
      'creator', c.name, 'assignees', a.members,
      'mine', a.mine, 'can_edit', coalesce(t.created_by = v_uid, false) or v_leiar,
      'can_finish', coalesce(t.created_by = v_uid, false) or v_leiar or a.mine
    ) order by t.done, a.mine desc, t.created_at desc, t.id desc)
    from public.club_tasks t
    left join public.members c on c.id = t.created_by
    cross join lateral (
      select coalesce(json_agg(json_build_object('id', m.id, 'name', m.name) order by m.name), '[]'::json) as members,
             coalesce(bool_or(m.id = v_uid), false) as mine
      from public.club_task_assignees x
      join public.members m on m.id = x.member_id and m.status = 'approved'
      where x.task_id = t.id
    ) a), '[]'::json)
  );
end $$;

create function public.club_subtask_create(p_parent bigint, p_title text, p_description text, p_assignees uuid[])
returns void language plpgsql security definer set search_path = '' as $$
declare v_uid uuid := auth.uid(); v_id bigint;
begin
  if v_uid is null or not public.is_member() then raise exception 'not_member'; end if;
  p_title := btrim(coalesce(p_title, ''));
  p_description := btrim(coalesce(p_description, ''));
  if char_length(p_title) not between 2 and 120 or char_length(p_description) > 3000
    then raise exception 'bad_task'; end if;
  if exists (
    select 1 from unnest(p_assignees) as a(id)
    where not exists (select 1 from public.members m where m.id = a.id and m.status = 'approved')
  ) then raise exception 'bad_assignee'; end if;
  perform 1 from public.club_tasks where id = p_parent and parent_id is null for key share;
  if not found then raise exception 'not_found'; end if;
  insert into public.club_tasks(title, description, created_by, parent_id)
  values (p_title, p_description, v_uid, p_parent) returning id into v_id;
  insert into public.club_task_assignees(task_id, member_id)
  select v_id, id from unnest(p_assignees) as a(id) on conflict do nothing;
end $$;

revoke all on function public.club_subtask_create(bigint, text, text, uuid[]) from public, anon;
grant execute on function public.club_subtask_create(bigint, text, text, uuid[]) to authenticated;
