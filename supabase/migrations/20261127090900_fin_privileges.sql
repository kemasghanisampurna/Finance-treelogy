-- =============================================================================
-- Treelogy Finance · 09 · API privileges
-- -----------------------------------------------------------------------------
-- Runs last so it covers every finance function defined before it. A later
-- migration that adds a function must grant it explicitly (or re-run this).
-- =============================================================================

-- Nothing in finance is reachable without signing in. Signed-in users may call
-- the API functions (fin_*), each of which checks the caller's role, plus a
-- handful of pure helpers the report functions use. Everything else (fin__*)
-- runs only inside those functions.
do $$
declare
  f record;
begin
  for f in
    select p.oid::regprocedure as sig, p.proname
      from pg_proc p
      join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public' and p.proname like 'fin\_%'
  loop
    execute format('revoke all on function %s from public, anon, authenticated', f.sig);
    if f.proname not like 'fin\_\_%'
       or f.proname in ('fin__uuid', 'fin__text', 'fin__num', 'fin__date', 'fin__bool', 'fin__doc_label',
                        'fin__today', 'fin__channel_key', 'fin__open_items', 'fin__unit_cost') then
      execute format('grant execute on function %s to authenticated', f.sig);
    end if;
    execute format('grant execute on function %s to service_role', f.sig);
  end loop;
end;
$$;
