create table public.club_tasks (
  id bigint generated always as identity primary key,
  title text not null check (char_length(title) between 2 and 120),
  description text not null default '' check (char_length(description) <= 3000),
  created_by uuid references public.members(id) on delete set null,
  created_at timestamptz not null default now(),
  done boolean not null default false
);
create table public.club_task_assignees (
  task_id bigint not null references public.club_tasks(id) on delete cascade,
  member_id uuid not null references public.members(id) on delete cascade,
  primary key (task_id, member_id)
);
create index club_task_assignees_member_idx on public.club_task_assignees(member_id);
create table public.club_task_comments (
  id bigint generated always as identity primary key,
  task_id bigint not null references public.club_tasks(id) on delete cascade,
  author_name text not null,
  body text not null check (char_length(btrim(body)) between 1 and 2000),
  created_at timestamptz not null default now()
);
create index club_task_comments_task_idx on public.club_task_comments(task_id, id);
alter table public.club_tasks enable row level security;
alter table public.club_task_assignees enable row level security;
alter table public.club_task_comments enable row level security;
revoke all on public.club_tasks, public.club_task_assignees, public.club_task_comments from public, anon, authenticated;

create function public._club_task_leader()
returns boolean language sql stable set search_path = '' as $$
  select exists (select 1 from public.members where id = auth.uid() and status = 'approved'
    and role in ('President', 'Vice President'))
$$;
revoke all on function public._club_task_leader() from public, anon, authenticated;

create function public.club_tasks_data()
returns json language plpgsql stable security definer set search_path = '' as $$
declare v_uid uuid := auth.uid(); v_leiar boolean;
begin
  if v_uid is null or not public.is_member() then raise exception 'not_member'; end if;
  v_leiar := public._club_task_leader();
  return json_build_object(
    'members', coalesce((select json_agg(json_build_object('id', id, 'name', name) order by name)
      from public.members where status = 'approved'), '[]'::json),
    'tasks', coalesce((select json_agg(json_build_object(
      'id', t.id, 'title', t.title, 'description', t.description, 'done', t.done,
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

create function public.club_task_save(p_id bigint, p_title text, p_description text, p_assignees uuid[])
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
  if p_id is null then
    insert into public.club_tasks(title, description, created_by)
    values (p_title, p_description, v_uid) returning id into v_id;
  else
    update public.club_tasks set title = p_title, description = p_description
    where id = p_id and (created_by = v_uid or public._club_task_leader())
    returning id into v_id;
    if not found then raise exception 'not_allowed'; end if;
  end if;
  delete from public.club_task_assignees
    where task_id = v_id and not member_id = any(coalesce(p_assignees, '{}'::uuid[]));
  insert into public.club_task_assignees(task_id, member_id)
  select v_id, id from unnest(p_assignees) as a(id) on conflict do nothing;
end $$;

create function public.club_task_set_done(p_id bigint, p_done boolean)
returns void language plpgsql security definer set search_path = '' as $$
declare v_uid uuid := auth.uid();
begin
  if v_uid is null or not public.is_member() then raise exception 'not_member'; end if;
  update public.club_tasks t set done = p_done
  where t.id = p_id and (t.created_by = v_uid or public._club_task_leader() or exists (
    select 1 from public.club_task_assignees a where a.task_id = t.id and a.member_id = v_uid
  ));
  if not found then raise exception 'not_allowed'; end if;
end $$;

create function public.club_task_discussion(p_id bigint, p_before bigint default null)
returns json language plpgsql stable security definer set search_path = '' as $$
begin
  if auth.uid() is null or not public.is_member() then raise exception 'not_member'; end if;
  return (
    select json_build_object('title', t.title, 'comments', (
      select coalesce(json_agg(c order by c.id desc), '[]'::json)
      from (select id, author_name, body, created_at from public.club_task_comments
        where task_id = t.id and (p_before is null or id < p_before)
        order by id desc limit 51) c
    ))
    from public.club_tasks t where t.id = p_id
  );
end $$;

create function public.club_task_comment_post(p_id bigint, p_body text)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if auth.uid() is null or not public.is_member() then raise exception 'not_member'; end if;
  p_body := btrim(coalesce(p_body, ''));
  if char_length(p_body) not between 1 and 2000 then raise exception 'bad_body'; end if;
  insert into public.club_task_comments(task_id, author_name, body)
  select p_id, coalesce(name, 'Medlem'), p_body from public.members where id = auth.uid();
end $$;

revoke all on function public.club_tasks_data(), public.club_task_save(bigint, text, text, uuid[]),
  public.club_task_set_done(bigint, boolean), public.club_task_discussion(bigint, bigint),
  public.club_task_comment_post(bigint, text) from public, anon;
grant execute on function public.club_tasks_data(), public.club_task_save(bigint, text, text, uuid[]),
  public.club_task_set_done(bigint, boolean), public.club_task_discussion(bigint, bigint),
  public.club_task_comment_post(bigint, text) to authenticated;
