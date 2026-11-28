#!/usr/bin/env bash
# The data-moving half of the migration, run ON THE VPS by migrate.sh (copy / verify).
#
# Why the VPS and not the laptop: from the laptop a dump from Sydney crawled at ~30 KB/s and
# once stalled mid-COPY; from the VPS the same 25 MB dump takes ~30 s, and Singapore is 18 ms
# away. Downtime is decided by this step, so it runs where the network is best.
#
# Credentials: ~/treelogy-migrate/creds.env (mode 600, uploaded by migrate.sh). They are handed
# to libpq through PGPASSWORD and a password-less conninfo, so nothing secret appears in `ps`.
set -euo pipefail

DIR="$HOME/treelogy-migrate"
cd "$DIR"
umask 077

while IFS='=' read -r key value || [[ -n "$key" ]]; do
  [[ "$key" =~ ^[A-Z_][A-Z0-9_]*$ ]] && export "$key=$value"
done < creds.env

# postgresql://user:password@host:port/db  ->  password + conninfo without it.
# Keepalives and tcp_user_timeout turn a dead link into an error within ~30 s instead of a hang.
split_url() {
  local rest="${1#*://}" user pass hostport db
  user="${rest%%:*}"; rest="${rest#*:}"
  pass="${rest%@*}";  rest="${rest##*@}"
  hostport="${rest%%/*}"; db="${rest#*/}"; db="${db%%\?*}"
  printf '%s\n%s\n' "$pass" "host=${hostport%%:*} port=${hostport##*:} user=$user dbname=$db sslmode=require keepalives=1 keepalives_idle=10 keepalives_interval=5 keepalives_count=3 tcp_user_timeout=30000 application_name=treelogy-region-migration"
}
{ read -r OLD_PW; read -r OLD_CONN; } < <(split_url "$OLD_DB_URL")
{ read -r NEW_PW; read -r NEW_CONN; } < <(split_url "$NEW_DB_URL")
export PGCONNECT_TIMEOUT=15

pold() { PGPASSWORD="$OLD_PW" psql -d "$OLD_CONN" -X -q -v ON_ERROR_STOP=1 "$@"; }
pnew() { PGPASSWORD="$NEW_PW" psql -d "$NEW_CONN" -X -q -v ON_ERROR_STOP=1 "$@"; }
die()  { printf 'STOP: %s\n' "$*" >&2; exit 1; }

# The refs were checked on the laptop; check again here, where the writes happen.
[[ "$OLD_CONN" == *"user=postgres.ylkdmznaqnfeviqptrxi "* ]] || die "OLD is not the Sydney project"
[[ "$NEW_CONN" == *"user=postgres.ungdqnpagwvtzmjazzos "* ]] || die "NEW is not the Singapore project"

# pg_dump from OLD into a file: three attempts, each capped at 10 minutes.
dump() {
  local out="$1"; shift
  local attempt started
  for attempt in 1 2 3; do
    started=$SECONDS
    if PGPASSWORD="$OLD_PW" timeout 600 pg_dump -d "$OLD_CONN" "$@" -f "$out"; then
      echo "  $out: $(du -h "$out" | cut -f1) in $((SECONDS - started))s"
      return 0
    fi
    echo "  $out: attempt $attempt failed" >&2
  done
  die "pg_dump failed three times for $out"
}

cmd_copy() {
  echo "== Dump from OLD (Sydney)"
  rm -f verified
  dump data_public.sql --data-only --no-owner --no-privileges -n public -n supabase_migrations
  # Auth rows as INSERTs with column names: the two projects may run different Auth versions.
  dump data_auth.sql --data-only --no-owner --no-privileges --column-inserts -t auth.users -t auth.identities

  echo "== Load into NEW (Singapore): empty, load, one transaction, triggers off"
  pnew -At -c "select 'truncate table ' || string_agg(format('%I.%I', schemaname, tablename), ', ') || ' restart identity cascade;'
                 from pg_tables where schemaname in ('public', 'supabase_migrations')" > empty.sql
  printf 'delete from auth.identities;\ndelete from auth.users;\n' >> empty.sql
  local started=$SECONDS
  pnew --single-transaction \
       -f empty.sql \
       -c "set session_replication_role = replica" \
       -f data_public.sql \
       -f data_auth.sql \
       -c "set session_replication_role = origin" \
       -c "notify pgrst, 'reload schema'"
  echo "  loaded in $((SECONDS - started))s"
  # Fresh planner statistics, so the first queries after the switch are not planned blind.
  pnew -At -c "select format('analyze %I.%I;', schemaname, tablename) from pg_tables where schemaname = 'public'" | pnew
  echo "  statistics refreshed (analyze)"
}

cmd_verify() {
  echo "== Fingerprint OLD vs NEW (schema, grants, row counts, content checksum of every row)"
  pold -At -f fingerprint.sql > fp.old &
  pnew -At -f fingerprint.sql > fp.new &
  wait %1 || die "fingerprint failed on OLD"
  wait %2 || die "fingerprint failed on NEW"
  sum_rows() { awk -F'|' '/^rows\|/{n++; s+=$3} END{printf "%d tables, %d rows", n, s}' "$1"; }
  echo "  OLD: $(wc -l < fp.old) items · $(sum_rows fp.old) · $(grep -c '^content|' fp.old) tables checksummed"
  echo "  NEW: $(wc -l < fp.new) items · $(sum_rows fp.new) · $(grep -c '^content|' fp.new) tables checksummed"
  echo "  orders: OLD $(grep '^rows|public.orders|' fp.old | cut -d'|' -f3) · NEW $(grep '^rows|public.orders|' fp.new | cut -d'|' -f3)"
  if diff -u fp.old fp.new > fp.diff; then
    date -u +%s > verified
    echo "IDENTICAL: every row's content, every count, schema, grants and roles match"
  else
    rm -f verified
    echo "DIFFERENCES (- old, + new):"
    grep -E '^[-+][^-+]' fp.diff | cut -c1-200 | head -60
    exit 1
  fi
}

case "${1:-}" in
  copy)   cmd_copy ;;
  verify) cmd_verify ;;
  *) die "usage: remote.sh copy|verify" ;;
esac
