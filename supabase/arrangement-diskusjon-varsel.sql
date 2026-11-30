-- Køyr etter arrangement-diskusjon.sql.
create table public.event_comment_reads (
  member_id uuid not null references public.members(id) on delete cascade,
  event_id bigint not null references public.cal_events(id) on delete cascade,
  last_comment_id bigint not null,
  primary key (member_id, event_id)
);
create index event_comment_reads_event_id_idx on public.event_comment_reads (event_id);
alter table public.event_comment_reads enable row level security;
revoke all on public.event_comment_reads from public, anon, authenticated;

alter table public.event_comments add column push_claimed boolean not null default false;
grant select, update (push_claimed) on public.event_comments to service_role;
grant select (id, title) on public.cal_events to service_role;

create function public.event_discussion_unread(p_ids bigint[])
returns bigint[] language plpgsql stable security definer set search_path = '' as $$
begin
  if auth.uid() is null or not public.is_member() then raise exception 'not_member'; end if;
  return array(
    select e.id from public.cal_events e
    left join public.event_comment_reads r on r.event_id = e.id and r.member_id = auth.uid()
    where e.id = any(p_ids) and exists (
      select 1 from public.event_comments c
      where c.event_id = e.id and c.id > coalesce(r.last_comment_id, 0)
        and c.author_id is distinct from auth.uid()
    )
  );
end $$;

create function public.event_discussion_seen(p_id bigint, p_comment_id bigint)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if auth.uid() is null or not public.is_member() then raise exception 'not_member'; end if;
  insert into public.event_comment_reads as r (member_id, event_id, last_comment_id)
  select auth.uid(), event_id, id from public.event_comments
  where id = p_comment_id and event_id = p_id
  on conflict (member_id, event_id) do update
    set last_comment_id = greatest(r.last_comment_id, excluded.last_comment_id);
end $$;

create function public.event_comment_post(p_id bigint, p_body text)
returns bigint language plpgsql security definer set search_path = '' as $$
declare v_id bigint;
begin
  if auth.uid() is null or not public.is_member() then raise exception 'not_member'; end if;
  p_body := btrim(coalesce(p_body, ''));
  if char_length(p_body) not between 1 and 2000 then raise exception 'bad_body'; end if;
  -- Gjer rekkjefølgja på kommentar-ID lik publiseringsrekkjefølgja i tråden.
  perform 1 from public.cal_events where id = p_id for no key update;
  if not found then raise exception 'not_found'; end if;
  insert into public.event_comments (event_id, author_id, author_name, body)
  select p_id, id, coalesce(name, 'Medlem'), p_body
  from public.members where id = auth.uid()
  returning id into v_id;
  return v_id;
end $$;

create or replace function public.event_comment_send(p_id bigint, p_body text)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform public.event_comment_post(p_id, p_body);
end $$;

revoke execute on function public.event_discussion_unread(bigint[]),
  public.event_discussion_seen(bigint, bigint), public.event_comment_post(bigint, text) from public, anon;
grant execute on function public.event_discussion_unread(bigint[]),
  public.event_discussion_seen(bigint, bigint), public.event_comment_post(bigint, text) to authenticated;
