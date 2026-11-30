-- Køyr etter chat.sql, kalender.sql og kafe.sql.
begin;

alter table public.chat_messages add column if not exists edited_at timestamptz;

create table if not exists public.chat_likes (
  message_id bigint not null references public.chat_messages(id) on delete cascade,
  member_id uuid not null references public.members(id) on delete cascade,
  primary key (message_id, member_id)
);
alter table public.chat_likes enable row level security;
revoke all on public.chat_likes from anon, authenticated;

create or replace function public.chat_edit(p_id bigint, p_body text)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.is_member() then raise exception 'not_member'; end if;
  p_body := trim(coalesce(p_body, ''));
  if length(p_body) not between 1 and 2000 then raise exception 'bad_body'; end if;

  update public.chat_messages set body = p_body, edited_at = now()
  where id = p_id and author_id = auth.uid() and not system and event_id is null;
  if not found then raise exception 'cannot_edit_message'; end if;
end $$;

create or replace function public.chat_set_like(p_id bigint, p_liked boolean)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.is_member() then raise exception 'not_member'; end if;

  if p_liked then
    insert into public.chat_likes (message_id, member_id)
    select id, auth.uid() from public.chat_messages
    where id = p_id and author_id is distinct from auth.uid()
    on conflict do nothing;
  else
    delete from public.chat_likes where message_id = p_id and member_id = auth.uid();
  end if;
end $$;

create or replace function public.chat_message_states(p_from bigint)
returns json language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_member() then raise exception 'not_member'; end if;

  return coalesce((
    select json_object_agg(m.id, json_build_object(
      'edited_body', case when m.edited_at is not null then m.body end,
      'can_edit', coalesce(m.author_id = auth.uid(), false) and not m.system and m.event_id is null,
      'can_like', m.author_id is distinct from auth.uid(),
      'likes', l.total,
      'liked', l.mine
    ))
    from public.chat_messages m
    cross join lateral (
      select count(*) as total, coalesce(bool_or(member_id = auth.uid()), false) as mine
      from public.chat_likes where message_id = m.id
    ) l
    where m.id >= p_from
  ), '{}'::json);
end $$;

revoke execute on function public.chat_edit(bigint, text), public.chat_set_like(bigint, boolean),
  public.chat_message_states(bigint) from public, anon;
grant execute on function public.chat_edit(bigint, text), public.chat_set_like(bigint, boolean),
  public.chat_message_states(bigint) to authenticated;

commit;
