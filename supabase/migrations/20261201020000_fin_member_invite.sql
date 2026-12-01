-- =============================================================================
-- Treelogy Finance · 29 · Invite a user by email
-- -----------------------------------------------------------------------------
-- An owner or admin no longer has to make up a temporary password and pass it
-- on. fin_admin_invite_user creates the account with no usable password (a
-- random one nobody knows) and marks it invited; the API then e-mails a
-- one-time link to /atur-sandi, where the user chooses their own password and
-- is signed in. Calling it again for someone who is already a member is
-- "send the link again" (an expired invitation, a forgotten password), under
-- the same rules as resetting their password.
-- =============================================================================

alter table public.fin_members
  add column if not exists invited_at timestamptz;

create or replace function public.fin_admin_invite_user(p_email text, p_full_name text, p_role text)
returns jsonb
language plpgsql security definer set search_path = '' as $function$
declare
  v_email text := lower(btrim(coalesce(p_email, '')));
  v_name  text := btrim(coalesce(p_full_name, ''));
  v_role  text := coalesce(nullif(btrim(coalesce(p_role, '')), ''), 'accountant');
  v_m     public.fin_members%rowtype;
  v_id    uuid;
begin
  perform public.fin__require('owner', 'admin');
  if v_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then
    raise exception 'Invalid email address.';
  end if;

  select * into v_m from public.fin_members where lower(email) = v_email for update;
  if found then
    -- Already a member: send the link again.
    if not v_m.is_active then
      raise exception '% is deactivated. Turn them back on (Edit → Active) before sending a link.', v_email;
    end if;
    if not public.fin__is_system() and public.fin_role() <> 'owner' and v_m.role in ('owner', 'admin') then
      raise exception 'Only an owner can send a password link to an owner or admin.' using errcode = '42501';
    end if;
    update public.fin_members set invited_at = now(), updated_at = now() where user_id = v_m.user_id;
    perform public.fin__log('update', 'member', v_m.user_id::text, 'Sent a password link to ' || v_email, null);
    return jsonb_build_object('user_id', v_m.user_id, 'email', v_m.email,
                              'full_name', v_m.full_name, 'role', v_m.role, 'resent', true);
  end if;

  if v_role not in ('owner', 'admin', 'accountant', 'viewer') then
    raise exception 'Unknown role.';
  end if;
  if v_role in ('owner', 'admin') and not public.fin__is_system() and public.fin_role() <> 'owner' then
    raise exception 'Only an owner can add an owner or admin.' using errcode = '42501';
  end if;
  if v_name = '' then
    raise exception 'Full name is required.';
  end if;

  select id into v_id from auth.users where lower(email) = v_email and deleted_at is null limit 1;
  if v_id is null then
    v_id := gen_random_uuid();
    -- A password nobody knows: the account is reachable only through the e-mailed link.
    insert into auth.users (
      instance_id, id, aud, role, email, encrypted_password, email_confirmed_at,
      raw_app_meta_data, raw_user_meta_data, created_at, updated_at,
      confirmation_token, recovery_token, email_change_token_new, email_change)
    values (
      '00000000-0000-0000-0000-000000000000', v_id, 'authenticated', 'authenticated', v_email,
      extensions.crypt(encode(extensions.gen_random_bytes(32), 'base64'), extensions.gen_salt('bf', 10)), now(),
      jsonb_build_object('provider', 'email', 'providers', jsonb_build_array('email')),
      jsonb_build_object('full_name', v_name), now(), now(), '', '', '', '');
    insert into auth.identities (id, user_id, provider_id, provider, identity_data, created_at, updated_at)
    values (gen_random_uuid(), v_id, v_id::text, 'email',
            jsonb_build_object('sub', v_id::text, 'email', v_email, 'email_verified', true, 'phone_verified', false),
            now(), now());
  end if;

  insert into public.fin_members (user_id, email, full_name, role, must_change_password, created_by, invited_at)
  values (v_id, v_email, v_name, v_role, true, (select auth.uid()), now());

  perform public.fin__log('create', 'member', v_id::text, 'Invited ' || v_email || ' (' || v_role || ')', null);
  return jsonb_build_object('user_id', v_id, 'email', v_email, 'full_name', v_name, 'role', v_role, 'resent', false);
end;
$function$;

revoke all on function public.fin_admin_invite_user(text, text, text) from public, anon;
grant execute on function public.fin_admin_invite_user(text, text, text) to authenticated, service_role;
