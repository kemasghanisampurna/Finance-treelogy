-- Everything that must be identical between the old and the new project, one line per item:
--   kind|name|value
-- Run against both databases and diff the output. Grants are compared by grantee and
-- privilege only (the grantor differs between projects and does not matter).
--
-- `content` lines are a checksum of every row of every table: md5 of each row's text, sorted,
-- then hashed together. Equal checksums mean the same rows with the same values, whatever
-- their physical order. Text output is pinned below so both servers render values alike.
set timezone = 'UTC';
set datestyle = 'ISO, YMD';
set intervalstyle = 'postgres';
set extra_float_digits = 1;
set bytea_output = 'hex';

with acl as (
  select c.oid,
         coalesce((select string_agg(case when a.grantee = 0 then 'PUBLIC' else a.grantee::regrole::text end
                                     || '=' || a.privilege_type, ',' order by 1)
                     from aclexplode(c.relacl) a
                    where a.grantee = 0 or a.grantee::regrole::text not in ('postgres', 'supabase_admin')), '') as grants
    from pg_class c
)
select line from (
  -- exact row counts of every table that carries data across
  select 'rows|' || format('%I.%I', n.nspname, c.relname) || '|'
         || (xpath('/row/n/text()',
                   query_to_xml(format('select count(*) as n from %I.%I', n.nspname, c.relname), false, true, '')))[1]::text as line
    from pg_class c join pg_namespace n on n.oid = c.relnamespace
   where c.relkind in ('r', 'p')
     and (n.nspname in ('public', 'supabase_migrations') or (n.nspname = 'auth' and c.relname in ('users', 'identities')))
  union all
  -- content checksum of every row (public + migration history)
  select 'content|' || format('%I.%I', n.nspname, c.relname) || '|'
         || (xpath('/row/h/text()',
                   query_to_xml(format('select md5(coalesce(string_agg(r, '''' order by r), '''')) as h
                                          from (select md5(t::text) as r from %I.%I t) x', n.nspname, c.relname),
                                false, true, '')))[1]::text
    from pg_class c join pg_namespace n on n.oid = c.relnamespace
   where c.relkind in ('r', 'p') and n.nspname in ('public', 'supabase_migrations')
  union all
  -- auth rows by the columns that matter (the Auth versions may add columns of their own)
  select 'content|auth.users|' || md5(coalesce(string_agg(r, '' order by r), ''))
    from (select md5(concat_ws('|', id, email, encrypted_password, email_confirmed_at, created_at,
                               raw_app_meta_data::text, raw_user_meta_data::text, banned_until, deleted_at)) as r
            from auth.users) x
  union all
  select 'content|auth.identities|' || md5(coalesce(string_agg(r, '' order by r), ''))
    from (select md5(concat_ws('|', id, user_id, provider, provider_id, identity_data::text)) as r
            from auth.identities) x
  union all
  select 'function|' || p.oid::regprocedure::text || '|' || md5(pg_get_functiondef(p.oid))
         || ':owner=' || pg_get_userbyid(p.proowner)
         || ':grants=' || coalesce((select string_agg(case when a.grantee = 0 then 'PUBLIC' else a.grantee::regrole::text end
                                                       || '=' || a.privilege_type, ',' order by 1)
                                      from aclexplode(p.proacl) a
                                     where a.grantee = 0 or a.grantee::regrole::text not in ('postgres', 'supabase_admin')), '')
    from pg_proc p where p.pronamespace = 'public'::regnamespace and p.prokind in ('f', 'p')
  union all
  select 'column|' || table_name || '.' || column_name || '|' || data_type || ':' || is_nullable || ':' || coalesce(column_default, '')
    from information_schema.columns where table_schema = 'public'
  union all
  select 'constraint|' || conrelid::regclass::text || '.' || conname || '|' || md5(pg_get_constraintdef(oid))
    from pg_constraint where connamespace = 'public'::regnamespace
  union all
  select 'index|' || indexname || '|' || md5(indexdef) from pg_indexes where schemaname = 'public'
  union all
  select 'trigger|' || t.tgrelid::regclass::text || '.' || t.tgname || '|' || md5(pg_get_triggerdef(t.oid))
    from pg_trigger t join pg_class c on c.oid = t.tgrelid
   where not t.tgisinternal and c.relnamespace = 'public'::regnamespace
  union all
  select 'policy|' || tablename || '.' || policyname || '|'
         || md5(cmd || '/' || array_to_string(roles, ',') || '/' || coalesce(qual, '') || '/' || coalesce(with_check, ''))
    from pg_policies where schemaname = 'public'
  union all
  select 'relation|' || c.relname || '|kind=' || c.relkind::text || ':rls=' || c.relrowsecurity
         || ':owner=' || pg_get_userbyid(c.relowner) || ':grants=' || acl.grants
    from pg_class c join acl on acl.oid = c.oid
   where c.relnamespace = 'public'::regnamespace and c.relkind in ('r', 'p', 'v', 'm', 'S')
  union all
  select 'sequence|' || sequencename || '|' || coalesce(last_value::text, 'unset') from pg_sequences where schemaname = 'public'
  union all
  select 'role|' || r.rolname || '|login=' || r.rolcanlogin || ':inherit=' || r.rolinherit
         || ':config=' || coalesce((select string_agg(x, ',' order by x) from unnest(r.rolconfig) x), '')
         || ':member_of=' || coalesce((select string_agg(b.rolname, ',' order by b.rolname)
                                         from pg_auth_members m join pg_roles b on b.oid = m.roleid where m.member = r.oid), '')
    from pg_roles r where r.rolname = 'fin_app'
  union all
  -- default privileges for objects created later in public (grantor stripped)
  select 'default_acl|' || pg_get_userbyid(d.defaclrole) || '.' || d.defaclobjtype::text || '|'
         || coalesce((select string_agg(case when a.grantee = 0 then 'PUBLIC' else a.grantee::regrole::text end
                                        || '=' || a.privilege_type, ',' order by 1)
                        from aclexplode(d.defaclacl) a), '')
    from pg_default_acl d where d.defaclnamespace = 'public'::regnamespace
  union all
  select 'extension|' || extname || '|' || extnamespace::regnamespace::text from pg_extension
   where extname in ('pgcrypto', 'uuid-ossp', 'pg_stat_statements', 'supabase_vault')
) x
order by line;
