-- Køyr etter kafe.sql.
create table public.kafe_rsvp_notices (
  event_id bigint not null references public.cal_events(id) on delete cascade,
  member_id uuid not null references public.members(id) on delete cascade,
  primary key (event_id, member_id)
);
alter table public.kafe_rsvp_notices enable row level security;
revoke all on public.kafe_rsvp_notices from public, anon, authenticated;

create function public._kafe_rsvp_notice()
returns trigger language plpgsql security definer set search_path = '' as $$
declare v_secret text;
begin
  if not new.svar or not exists (
    select 1 from public.cal_events where id = new.event_id and auto
      and dato = (now() at time zone 'Europe/Oslo')::date
  ) then return new; end if;
  select cron_secret into v_secret from public.push_config where id = 1;
  if v_secret is null then return new; end if;

  begin
    insert into public.kafe_rsvp_notices (event_id, member_id)
    values (new.event_id, new.member_id) on conflict do nothing;
    if found then
      perform net.http_post(
        url := 'https://yrozxcxjqxfwbbdwlwwi.supabase.co/functions/v1/chat-push',
        headers := jsonb_build_object('Content-Type', 'application/json', 'x-kafe-secret', v_secret),
        body := jsonb_build_object('action', 'kafe_ja', 'event_id', new.event_id, 'member_id', new.member_id));
    end if;
  exception when others then
    raise warning 'Klarte ikkje å leggje kafévarselet i kø: %', sqlstate;
  end;
  return new;
end $$;
revoke all on function public._kafe_rsvp_notice() from public, anon, authenticated;

create trigger kafe_rsvp_notice after insert or update of svar on public.event_rsvp
for each row execute function public._kafe_rsvp_notice();

create function public.kafe_attendee_for_notice(p_event bigint, p_member uuid)
returns text language sql stable security definer set search_path = '' as $$
  select m.name
  from public.event_rsvp r
  join public.members m on m.id = r.member_id and m.status = 'approved'
  join public.cal_events e on e.id = r.event_id and e.auto
  where r.event_id = p_event and r.member_id = p_member and r.svar
    and e.dato = (now() at time zone 'Europe/Oslo')::date
$$;
revoke all on function public.kafe_attendee_for_notice(bigint, uuid) from public, anon, authenticated;
grant execute on function public.kafe_attendee_for_notice(bigint, uuid) to service_role;

create function public.chat_event_cards(p_ids bigint[])
returns setof json language plpgsql stable security definer set search_path = '' as $$
begin
  if auth.uid() is null or not public.is_member() then raise exception 'not_member'; end if;
  return query select public._event_json(e.id) from public.cal_events e
    where e.id = any(p_ids) and exists (select 1 from public.chat_messages m where m.event_id = e.id);
end $$;
revoke all on function public.chat_event_cards(bigint[]) from public, anon;
grant execute on function public.chat_event_cards(bigint[]) to authenticated;
