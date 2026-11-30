-- Køyr etter quiz-oppsettet og medlemsregisteret.
create table public.quiz_desk_codes (
  code text primary key,
  issuer uuid not null references public.members(id) on delete cascade,
  event_id bigint not null references public.events(id) on delete cascade,
  expires_at timestamptz not null,
  session_key uuid unique,
  session_expires_at timestamptz
);
alter table public.quiz_desk_codes enable row level security;
revoke all on public.quiz_desk_codes from public, anon, authenticated;

create or replace function public.is_admin()
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.members
    where id = auth.uid() and status = 'approved' and role in ('President', 'Vice President')
  )
$$;

create function public.quiz_role(p_key uuid default null)
returns text language sql stable security definer set search_path = '' as $$
  select case
    when p_key is null and public.is_admin() then 'admin'
    when p_key is null and public.is_member() then 'master'
    when exists (
      select 1 from public.quiz_desk_codes c join public.members m on m.id = c.issuer
      where c.session_key = p_key and c.session_expires_at > now()
        and c.event_id = public.current_event_id() and m.status = 'approved'
    ) then 'master'
  end
$$;

create function public.quiz_desk_create_code()
returns text language plpgsql security definer set search_path = '' as $$
declare v_code text := upper(replace(gen_random_uuid()::text, '-', ''));
begin
  if not public.is_member() then raise exception 'not_allowed'; end if;
  v_code := left(v_code, 10) || substr(v_code, 18, 6);
  delete from public.quiz_desk_codes
  where expires_at < now() and (session_expires_at is null or session_expires_at < now());
  insert into public.quiz_desk_codes (code, issuer, event_id, expires_at)
  values (v_code, auth.uid(), public.current_event_id(), now() + interval '10 minutes');
  return v_code;
end $$;

create function public.quiz_desk_redeem(p_code text)
returns uuid language plpgsql security definer set search_path = '' as $$
declare v_key uuid;
begin
  update public.quiz_desk_codes c
  set session_key = gen_random_uuid(), session_expires_at = now() + interval '12 hours'
  where c.code = upper(regexp_replace(p_code, '[[:space:]-]', '', 'g'))
    and c.expires_at > now() and c.session_key is null
    and c.event_id = public.current_event_id()
    and exists (select 1 from public.members m where m.id = c.issuer and m.status = 'approved')
  returning session_key into v_key;
  if v_key is null then raise exception 'invalid_code'; end if;
  return v_key;
end $$;

create function public.quiz_desk_sign_out(p_key uuid)
returns void language sql security definer set search_path = '' as $$
  delete from public.quiz_desk_codes where session_key = p_key
$$;

create function public.quiz_desk_data(p_key uuid default null)
returns json language plpgsql stable security definer set search_path = '' as $$
declare v_event bigint := public.current_event_id();
begin
  if public.quiz_role(p_key) is null then raise exception 'not_allowed'; end if;
  return (
    select json_build_object(
      'eventId', e.id,
      'ev', json_build_object('first_start', e.first_start, 'active_route_id', e.active_route_id),
      'ruter', case when r.id is null then '[]'::json else json_build_array(json_build_object('id', r.id, 'name', r.name)) end,
      'deltakarar', coalesce((
        select json_agg(json_build_object('id', p.id, 'name', p.name, 'phone', p.phone,
                                        'paid', p.paid, 'group_id', p.group_id) order by p.id)
        from public.participants p where p.event_id = e.id
      ), '[]'::json),
      'grupper', coalesce((
        select json_agg(json_build_object(
          'id', g.id, 'name', g.name, 'start_at', g.start_at, 'finished_at', g.finished_at,
          'leader_participant_id', g.leader_participant_id, 'leader_linked', g.leader_token is not null,
          'bind_token', g.bind_token
        ) order by g.position)
        from public.groups g where g.event_id = e.id
      ), '[]'::json)
    ) from public.events e left join public.routes r on r.id = e.active_route_id
    where e.id = v_event
  );
end $$;

create function public.quiz_desk_register(p_name text, p_phone text, p_key uuid default null)
returns void language plpgsql security definer set search_path = '' as $$
declare v_event bigint := public.current_event_id();
begin
  if public.quiz_role(p_key) is null then raise exception 'not_allowed'; end if;
  p_name := btrim(coalesce(p_name, ''));
  p_phone := public._norm_tlf(p_phone);
  if length(p_name) not between 2 and 80 then raise exception 'bad_name'; end if;
  if coalesce(p_phone, '') <> '' and p_phone !~ '^[0-9]{8}$' then raise exception 'bad_phone'; end if;
  perform 1 from public.events where id = v_event for no key update;
  if not found then raise exception 'no_event'; end if;
  if p_phone <> '' and exists (
    select 1 from public.participants where event_id = v_event and public._norm_tlf(phone) = p_phone
  ) then raise exception 'phone_exists'; end if;
  insert into public.participants (event_id, name, phone, paid)
  values (v_event, p_name, coalesce(p_phone, ''), false);
end $$;

create function public.quiz_desk_paid(p_id bigint, p_paid boolean, p_key uuid default null)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if public.quiz_role(p_key) is null then raise exception 'not_allowed'; end if;
  if p_paid is null then raise exception 'invalid_payment'; end if;
  update public.participants set paid = p_paid where id = p_id and event_id = public.current_event_id();
  if not found then raise exception 'not_found'; end if;
end $$;

create function public.quiz_desk_move(p_id bigint, p_group bigint, p_key uuid default null)
returns void language plpgsql security definer set search_path = '' as $$
declare v_event bigint := public.current_event_id(); v_group bigint;
begin
  if public.quiz_role(p_key) is null then raise exception 'not_allowed'; end if;
  perform 1 from public.events where id = v_event for no key update;
  select group_id into v_group from public.participants where id = p_id and event_id = v_event for update;
  if not found then raise exception 'not_found'; end if;
  if v_group is not distinct from p_group then return; end if;
  if exists (select 1 from public.groups where id = v_group and leader_participant_id = p_id) then
    raise exception 'change_group_leader_first';
  end if;
  if p_group is not null and not exists (
    select 1 from public.groups where id = p_group and event_id = v_event
      and finished_at is null and (start_at is null or start_at > now())
  ) then raise exception 'group_unavailable'; end if;
  update public.participants set group_id = p_group where id = p_id;
end $$;

create function public.quiz_desk_leader(p_group bigint, p_participant bigint, p_key uuid default null)
returns void language plpgsql security definer set search_path = '' as $$
declare v_event bigint := public.current_event_id();
begin
  if public.quiz_role(p_key) is null then raise exception 'not_allowed'; end if;
  perform 1 from public.events where id = v_event for no key update;
  if not exists (
    select 1 from public.participants where id = p_participant and event_id = v_event and group_id = p_group
  ) then raise exception 'invalid_leader'; end if;
  update public.groups set leader_participant_id = p_participant,
    bind_token = public.ny_kode(24), leader_token = null
  where id = p_group and event_id = v_event;
  if not found then raise exception 'not_found'; end if;
end $$;

create function public.quiz_desk_leader_linked(p_group bigint, p_key uuid default null)
returns boolean language plpgsql stable security definer set search_path = '' as $$
begin
  if public.quiz_role(p_key) is null then raise exception 'not_allowed'; end if;
  return exists (
    select 1 from public.groups where id = p_group and event_id = public.current_event_id()
      and leader_token is not null and bind_token is null
  );
end $$;

revoke all on function public.quiz_desk_create_code() from public, anon;
grant execute on function public.quiz_desk_create_code() to authenticated;

revoke all on function public.quiz_role(uuid), public.quiz_desk_redeem(text), public.quiz_desk_sign_out(uuid),
  public.quiz_desk_data(uuid), public.quiz_desk_register(text, text, uuid), public.quiz_desk_paid(bigint, boolean, uuid),
  public.quiz_desk_move(bigint, bigint, uuid), public.quiz_desk_leader(bigint, bigint, uuid),
  public.quiz_desk_leader_linked(bigint, uuid) from public;
grant execute on function public.quiz_role(uuid), public.quiz_desk_redeem(text), public.quiz_desk_sign_out(uuid),
  public.quiz_desk_data(uuid), public.quiz_desk_register(text, text, uuid), public.quiz_desk_paid(bigint, boolean, uuid),
  public.quiz_desk_move(bigint, bigint, uuid), public.quiz_desk_leader(bigint, bigint, uuid),
  public.quiz_desk_leader_linked(bigint, uuid) to anon, authenticated;

create function public.quiz_desk_distribute(p_first_start timestamptz, p_key uuid default null)
returns json language plpgsql volatile security definer set search_path = public as $$
declare
  v_event bigint := public.current_event_id();
  v_n int;
  v_k int;
  v_interval int;
  i int;
begin
  if public.quiz_role(p_key) is null then
    raise exception 'not_allowed';
  end if;
  perform 1 from public.events where id = v_event for no key update;
  if p_first_start is null then raise exception 'invalid_start'; end if;
  if exists (select 1 from public.groups where event_id = v_event) then
    raise exception 'Det finst alt grupper. Nullstill (slett gruppene) før du fordeler på nytt.';
  end if;

  select count(*) into v_n from public.participants where event_id = v_event and paid;
  if v_n < 2 then
    raise exception 'Må ha minst 2 betalte deltakarar';
  end if;

  v_k := least(13, greatest(2, round(v_n / 5.0)::int));
  select start_interval_min into v_interval from public.events where id = v_event;
  v_interval := greatest(coalesce(v_interval, 10), 10);

  update public.participants set group_id = null where event_id = v_event;
  update public.events set first_start = p_first_start where id = v_event;

  for i in 1..v_k loop
    insert into public.groups (name, event_id, position, start_at)
    values ('Gruppe ' || i, v_event, i, p_first_start + make_interval(mins => (i - 1) * v_interval));
  end loop;

  with blanda as (
    select id, (row_number() over (order by random()) - 1) as rn
      from public.participants
     where event_id = v_event and paid
  )
  update public.participants p
     set group_id = g.id
    from blanda b
    join public.groups g on g.event_id = v_event and g.position = (b.rn % v_k) + 1
   where p.id = b.id;

  return json_build_object('groups', v_k, 'participants', v_n);
end $$;

create function public.quiz_desk_add_late(p_key uuid default null)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $quiz$
declare
  v_event bigint := public.current_event_id();
  v_interval int;
  v_first timestamptz;
  v_pool bigint[];
  v_over bigint[];
  v_take bigint[];
  v_n int;
  v_group bigint;
  v_pos int;
  v_start timestamptz;
  v_placed int := 0;
  v_new int := 0;
  v_moved int := 0;
  v_unplaced json;
  g record;
begin
  if public.quiz_role(p_key) is null then
    raise exception 'not_allowed';
  end if;
  perform 1 from public.events where id = v_event for no key update;
  if not exists (select 1 from public.groups where event_id = v_event) then
    raise exception 'Fordel grupper først';
  end if;
  select greatest(coalesce(start_interval_min, 10), 10), first_start into v_interval, v_first
    from public.events where id = v_event;

  v_pool := array(select id from public.participants
                   where event_id = v_event and paid and group_id is null order by id);
  if coalesce(array_length(v_pool, 1), 0) = 0 then
    return json_build_object('placed', 0, 'new_groups', 0, 'moved', 0, 'unplaced', '[]'::json);
  end if;

  while coalesce(array_length(v_pool, 1), 0) > 0 loop
    select gg.id into v_group
      from public.groups gg
     where gg.event_id = v_event and gg.finished_at is null and gg.start_at > now()
       and (select count(*) from public.participants x where x.group_id = gg.id) < 5
     order by (select count(*) from public.participants x where x.group_id = gg.id), gg.position desc
     limit 1;
    exit when v_group is null;
    update public.participants set group_id = v_group where id = v_pool[1];
    v_placed := v_placed + 1;
    v_pool := v_pool[2:];
  end loop;

  if coalesce(array_length(v_pool, 1), 0) > 0 then
    v_over := '{}';
    for g in select gg.id, gg.leader_participant_id from public.groups gg
              where gg.event_id = v_event and gg.finished_at is null and gg.start_at > now()
    loop
      v_over := v_over || array(
        select x.id from public.participants x
         where x.group_id = g.id and x.id is distinct from g.leader_participant_id
         order by x.id desc
         limit greatest(0, (select count(*) from public.participants y where y.group_id = g.id) - 5));
    end loop;

    while coalesce(array_length(v_pool, 1), 0) + coalesce(array_length(v_over, 1), 0) >= 3 loop
      select max(position), greatest(max(start_at), now()) + make_interval(mins => v_interval)
        into v_pos, v_start from public.groups where event_id = v_event;
      exit when (select count(*) from public.groups where event_id = v_event) >= 13
             or (v_first is not null and v_start > v_first + interval '2 hours');
      insert into public.groups (name, event_id, position, start_at)
      values ('Gruppe ' || (v_pos + 1), v_event, v_pos + 1, v_start)
      returning id into v_group;
      v_new := v_new + 1;
      v_take := coalesce(v_pool[1:5], '{}');
      v_pool := coalesce(v_pool[6:], '{}');
      v_n := least(5 - coalesce(array_length(v_take, 1), 0), coalesce(array_length(v_over, 1), 0));
      if v_n > 0 then
        v_take := v_take || v_over[1:v_n];
        v_over := coalesce(v_over[v_n + 1:], '{}');
        v_moved := v_moved + v_n;
      end if;
      update public.participants set group_id = v_group where id = any(v_take);
      v_placed := v_placed + coalesce(array_length(v_take, 1), 0);
    end loop;
  end if;

  while coalesce(array_length(v_pool, 1), 0) > 0 loop
    select gg.id into v_group
      from public.groups gg
     where gg.event_id = v_event and gg.finished_at is null and gg.start_at > now()
     order by (select count(*) from public.participants x where x.group_id = gg.id), gg.position desc
     limit 1;
    if v_group is null then
      select max(position), greatest(max(start_at), now()) + make_interval(mins => v_interval)
        into v_pos, v_start from public.groups where event_id = v_event;
      exit when (select count(*) from public.groups where event_id = v_event) >= 13
             or (v_first is not null and v_start > v_first + interval '2 hours');
      insert into public.groups (name, event_id, position, start_at)
      values ('Gruppe ' || (v_pos + 1), v_event, v_pos + 1, v_start)
      returning id into v_group;
      v_new := v_new + 1;
    end if;
    update public.participants set group_id = v_group where id = v_pool[1];
    v_placed := v_placed + 1;
    v_pool := v_pool[2:];
  end loop;

  select coalesce(json_agg(name order by id), '[]'::json) into v_unplaced
    from public.participants where id = any(v_pool);
  return json_build_object('placed', v_placed - v_moved, 'new_groups', v_new, 'moved', v_moved, 'unplaced', v_unplaced);
end $quiz$;

revoke all on function public.quiz_desk_distribute(timestamptz, uuid), public.quiz_desk_add_late(uuid) from public;
grant execute on function public.quiz_desk_distribute(timestamptz, uuid), public.quiz_desk_add_late(uuid) to anon, authenticated;

create or replace function public.distribute_groups(p_first_start timestamptz)
returns json language sql security invoker set search_path = '' as $$
  select public.quiz_desk_distribute(p_first_start)
$$;

create or replace function public.add_late_participants()
returns json language sql security invoker set search_path = '' as $$
  select public.quiz_desk_add_late()
$$;
