-- =============================================================================
-- Treelogy Finance · 12 · One round trip per API call
-- -----------------------------------------------------------------------------
-- The database is in another region than the backend, so the number of network
-- round trips per request matters more than anything the backend does itself.
-- BEGIN / SET LOCAL ROLE / set claims / query / COMMIT would be four or five.
--
-- fin__api does all of it inside ONE statement (one implicit transaction):
--   1. adopt the verified session   request.jwt.claims := p_claims
--   2. drop to the API role         SET LOCAL ROLE authenticated
--   3. run the operation            p_sql, with p_args as its only parameter $1
-- Everything after step 2 is subject to row level security and to the role
-- checks inside the fin_* functions, exactly as through the Supabase API.
--
-- It is SECURITY INVOKER and executable by fin_app only: it grants nothing the
-- backend role could not already do, and it is not reachable from the public
-- API (anon and authenticated cannot execute it).
-- p_sql must return a single jsonb value.
-- =============================================================================
create function public.fin__api(p_claims jsonb, p_sql text, p_args jsonb) returns jsonb
language plpgsql set search_path = '' as $$
declare
  v_result jsonb;
begin
  perform set_config('request.jwt.claims', coalesce(p_claims, '{}'::jsonb)::text, true);
  perform set_config('role', 'authenticated', true);
  execute p_sql into v_result using coalesce(p_args, '{}'::jsonb);
  return v_result;
end;
$$;

revoke all on function public.fin__api(jsonb, text, jsonb) from public, anon, authenticated;
grant execute on function public.fin__api(jsonb, text, jsonb) to fin_app;
