-- =============================================================================
-- Treelogy Finance · 11 · Database role for the application backend
-- -----------------------------------------------------------------------------
-- The Rust API connects through the transaction pooler as fin_app. The role
-- has no rights of its own (NOINHERIT): inside each transaction the backend
-- does  SET LOCAL ROLE authenticated  and sets request.jwt.claims to the
-- verified session, so row level security and every role check in the fin_*
-- functions apply exactly as they do through the Supabase API. Because the
-- session user is fin_app, never postgres, fin__is_system() is false for it.
--
-- The password is NOT part of this file. Set it out of band with a SCRAM
-- verifier so the plaintext never reaches the database logs:
--   alter role fin_app password 'SCRAM-SHA-256$4096:<salt>$<stored>:<server>';
-- (scripts/make-db-credentials.mjs generates both the password and verifier.)
-- =============================================================================
do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'fin_app') then
    create role fin_app login noinherit;
  end if;
end;
$$;

grant authenticated to fin_app;

-- A stuck request must not hold a pooled connection or a row lock for long.
alter role fin_app set statement_timeout = '20s';
alter role fin_app set idle_in_transaction_session_timeout = '30s';
alter role fin_app set lock_timeout = '8s';
