-- Hald e-post i medlemsregisteret i takt med innloggingskontoen.
create function public._sync_member_auth_email()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  update public.members set email = new.email where id = new.id and email is distinct from new.email;
  return new;
end $$;
revoke all on function public._sync_member_auth_email() from public, anon, authenticated;

create trigger member_auth_email_sync after update of email on auth.users
for each row when (old.email is distinct from new.email)
execute function public._sync_member_auth_email();

grant select (id, status, role) on public.members to service_role;
