-- Køyr etter kalender.sql.
create table public.event_comments (
  id bigint generated always as identity primary key,
  event_id bigint not null references public.cal_events(id) on delete cascade,
  author_id uuid references public.members(id) on delete set null,
  author_name text not null,
  body text not null check (char_length(btrim(body)) between 1 and 2000),
  created_at timestamptz not null default now()
);
create index event_comments_event_id_id_idx on public.event_comments (event_id, id);
alter table public.event_comments enable row level security;
revoke all on public.event_comments from public, anon, authenticated;

create function public.event_discussion(p_id bigint, p_before bigint default null)
returns json language plpgsql stable security definer set search_path = '' as $$
begin
  if auth.uid() is null or not public.is_member() then raise exception 'not_member'; end if;
  return (
    select json_build_object('title', e.title, 'comments', (
      select coalesce(json_agg(c order by c.id desc), '[]'::json)
      from (
        select id, author_name, body, created_at from public.event_comments
        where event_id = p_id and (p_before is null or id < p_before)
        order by id desc limit 51
      ) c
    ))
    from public.cal_events e where e.id = p_id
  );
end $$;

create function public.event_comment_send(p_id bigint, p_body text)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if auth.uid() is null or not public.is_member() then raise exception 'not_member'; end if;
  p_body := btrim(coalesce(p_body, ''));
  if char_length(p_body) not between 1 and 2000 then raise exception 'bad_body'; end if;
  insert into public.event_comments (event_id, author_id, author_name, body)
  select p_id, id, coalesce(name, 'Medlem'), p_body
  from public.members where id = auth.uid();
end $$;

revoke execute on function public.event_discussion(bigint, bigint),
  public.event_comment_send(bigint, text) from public, anon;
grant execute on function public.event_discussion(bigint, bigint),
  public.event_comment_send(bigint, text) to authenticated;
