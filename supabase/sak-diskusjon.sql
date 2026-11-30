-- Køyr etter arsmote.sql.
create table public.agm_discussion_comments (
  id bigint generated always as identity primary key,
  case_id bigint references public.agm_cases(id) on delete cascade,
  vote_id bigint references public.agm_votes(id) on delete cascade,
  author_name text not null,
  body text not null check (char_length(btrim(body)) between 1 and 2000),
  created_at timestamptz not null default now(),
  check (num_nonnulls(case_id, vote_id) = 1)
);
create index agm_discussion_comments_case_idx on public.agm_discussion_comments (case_id, id) where case_id is not null;
create index agm_discussion_comments_vote_idx on public.agm_discussion_comments (vote_id, id) where vote_id is not null;
alter table public.agm_discussion_comments enable row level security;
revoke all on public.agm_discussion_comments from public, anon, authenticated;

create function public._agm_discussion_title(p_kind text, p_id bigint)
returns text language sql stable set search_path = '' as $$
  select case p_kind
    when 'sak' then (
      select 'Diskusjon om saka' from public.agm_cases where id = p_id and not hidden
    )
    when 'forslag' then (select question from public.agm_votes where id = p_id)
  end
$$;
revoke all on function public._agm_discussion_title(text, bigint) from public, anon, authenticated;

create function public.agm_discussion(p_kind text, p_id bigint, p_before bigint default null)
returns json language plpgsql stable security definer set search_path = '' as $$
declare v_title text;
begin
  if auth.uid() is null or not public.is_member() then raise exception 'not_member'; end if;
  v_title := public._agm_discussion_title(p_kind, p_id);
  if v_title is null then return null; end if;
  return json_build_object('title', v_title, 'comments', (
    select coalesce(json_agg(c order by c.id desc), '[]'::json)
    from (
      select id, author_name, body, created_at
      from public.agm_discussion_comments
      where ((p_kind = 'sak' and case_id = p_id) or (p_kind = 'forslag' and vote_id = p_id))
        and (p_before is null or id < p_before)
      order by id desc limit 51
    ) c
  ));
end $$;

create function public.agm_discussion_post(p_kind text, p_id bigint, p_body text)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if auth.uid() is null or not public.is_member() then raise exception 'not_member'; end if;
  if p_kind = 'sak' then
    perform 1 from public.agm_cases where id = p_id and not hidden for share;
  elsif p_kind = 'forslag' then
    perform 1 from public.agm_votes where id = p_id for key share;
  else
    raise exception 'not_found';
  end if;
  if not found then raise exception 'not_found'; end if;
  p_body := btrim(coalesce(p_body, ''));
  if char_length(p_body) not between 1 and 2000 then raise exception 'bad_body'; end if;
  insert into public.agm_discussion_comments (case_id, vote_id, author_name, body)
  select case when p_kind = 'sak' then p_id end,
         case when p_kind = 'forslag' then p_id end,
         coalesce(name, 'Medlem'), p_body
  from public.members where id = auth.uid();
end $$;

revoke execute on function public.agm_discussion(text, bigint, bigint),
  public.agm_discussion_post(text, bigint, text) from public, anon;
grant execute on function public.agm_discussion(text, bigint, bigint),
  public.agm_discussion_post(text, bigint, text) to authenticated;
