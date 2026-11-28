#!/usr/bin/env bash
# Moves the shared Supabase database (omnichannel + Treelogy Finance) from the Sydney project
# to the Singapore project. Runs on the laptop; touches the VPS over ssh.
#
#   Preparation (any time before the cutover; the live system is not affected)
#     migrate.sh preflight     read-only checks: credentials, both databases, tools, VPS services
#     migrate.sh rehearse      schema + full data copy into the NEW project, then verify
#     migrate.sh prepare-env   write the Singapore env files next to the live ones (inactive)
#
#   Cutover (downtime starts at freeze, ends at switch)
#     migrate.sh freeze        stop every service and timer on the VPS that writes to the database
#     migrate.sh copy          empty the NEW project's tables and copy all data again from OLD (runs on the VPS)
#     migrate.sh verify        row counts, a checksum of every row, schema and grants, OLD vs NEW (on the VPS)
#     migrate.sh switch        only after an IDENTICAL verify: write the Singapore env files from the live
#                              ones, activate them and start everything that was stopped
#     migrate.sh smoke         post-switch checks
#     migrate.sh catchup       re-read the last days of orders from every marketplace into NEW, so a push
#                              that failed while the services were stopped is not lost
#     migrate.sh cleanup       remove the credentials and dumps from the VPS and the laptop
#
#   If anything is wrong after the switch
#     migrate.sh rollback      restore the Sydney env files and restart (the OLD project is never written to)
#
# Credentials come from $MIGRATE_ENV (default ~/.config/treelogy-finance/migrate-sg.env, mode 600).
set -euo pipefail

ENV_FILE="${MIGRATE_ENV:-$HOME/.config/treelogy-finance/migrate-sg.env}"
WORK="${MIGRATE_WORK:-$HOME/.config/treelogy-finance/migrate-work}"
PGBIN="${PGBIN:-/opt/homebrew/opt/postgresql@17/bin}"
HOST="${DEPLOY_HOST:-treelogy-vps}"
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
HERE="$ROOT/deploy/region-migration"

OLD_REF=ylkdmznaqnfeviqptrxi
NEW_REF=ungdqnpagwvtzmjazzos
OLD_POOLER=aws-0-ap-southeast-2.pooler.supabase.com
NEW_POOLER=aws-1-ap-southeast-1.pooler.supabase.com
NEW_PUBLISHABLE_KEY=sb_publishable_ZRUTV0exokpJ1GbQMdqBlg_p1UMOOie
FREEZE_LIST=/var/tmp/treelogy-freeze.list
# Units that must never run while the data is being copied, in stop order: timers first so nothing
# new starts, then the long-running writers. Anything else using the env files is found at runtime.
EXTRA_TIMERS="treelogy-deploy-poll.timer"

say()  { printf '\n== %s\n' "$*"; }
die()  { printf 'STOP: %s\n' "$*" >&2; exit 1; }
vps()  { ssh -o BatchMode=yes "$HOST" "$@" 2> >(grep -vE '___|AUTHORIZED|Terminated connection|Activity is logged|idcloudhost|^\s*$|^\s+\|' >&2); }

load_env() {
  [[ -f "$ENV_FILE" ]] || die "missing $ENV_FILE"
  [[ "$(stat -f %Lp "$ENV_FILE" 2>/dev/null || stat -c %a "$ENV_FILE")" == 600 ]] || die "$ENV_FILE must be mode 600"
  # Read KEY=value lines literally: generated passwords contain $, ? and the like, which
  # sourcing the file would expand.
  local key value
  while IFS='=' read -r key value || [[ -n "$key" ]]; do
    [[ "$key" =~ ^[A-Z_][A-Z0-9_]*$ ]] || continue
    value="${value%$'\r'}"
    if [[ "$value" == \"*\" || "$value" == \'*\' ]]; then value="${value:1:${#value}-2}"; fi
    export "$key=$value"
  done < "$ENV_FILE"
  [[ -n "${OLD_DB_URL:-}" && -n "${NEW_DB_URL:-}" ]] || die "OLD_DB_URL and NEW_DB_URL must be filled in $ENV_FILE"
  # The project ref in the connection string decides which database the pooler routes to.
  # Refuse anything ambiguous: emptying the wrong project would be unrecoverable.
  [[ "$OLD_DB_URL" == *"$OLD_REF"* && "$OLD_DB_URL" != *"$NEW_REF"* ]] || die "OLD_DB_URL does not point at the Sydney project ($OLD_REF)"
  [[ "$NEW_DB_URL" == *"$NEW_REF"* && "$NEW_DB_URL" != *"$OLD_REF"* ]] || die "NEW_DB_URL does not point at the Singapore project ($NEW_REF)"
  [[ "$NEW_DB_URL" == *":6543"* ]] && die "NEW_DB_URL uses the transaction pooler (6543); use the Session pooler (5432)"
  [[ "$OLD_DB_URL" == *":6543"* ]] && die "OLD_DB_URL uses the transaction pooler (6543); use the Session pooler (5432)"
  mkdir -p "$WORK" && chmod 700 "$WORK"
  # A connection to Sydney once stalled mid-COPY with no error; make dead links fail fast
  # (keepalives plus a 30 s cap on unacknowledged data) so dump_retry can start over.
  local tcp="keepalives=1&keepalives_idle=10&keepalives_interval=5&keepalives_count=3&tcp_user_timeout=30000"
  [[ "$OLD_DB_URL" == *\?* ]] && OLD_DB_URL+="&$tcp" || OLD_DB_URL+="?$tcp"
  [[ "$NEW_DB_URL" == *\?* ]] && NEW_DB_URL+="&$tcp" || NEW_DB_URL+="?$tcp"
  export PGCONNECT_TIMEOUT=15 PGAPPNAME=treelogy-region-migration
}

# pg_dump to a file, up to three attempts; a stalled or dropped connection just starts over.
dump_retry() {
  local out="$1"; shift
  local attempt
  for attempt in 1 2 3; do
    local started=$SECONDS
    if "$PGBIN/pg_dump" "$OLD_DB_URL" "$@" -f "$out"; then
      echo "  $(basename "$out"): $(du -h "$out" | cut -f1) in $((SECONDS - started))s"
      return 0
    fi
    echo "  $(basename "$out"): attempt $attempt failed, retrying" >&2
  done
  die "pg_dump failed three times for $(basename "$out")"
}

pold() { "$PGBIN/psql" "$OLD_DB_URL" -X -q -v ON_ERROR_STOP=1 "$@"; }
pnew() { "$PGBIN/psql" "$NEW_DB_URL" -X -q -v ON_ERROR_STOP=1 "$@"; }

# copy and verify run on the VPS (see remote.sh for why). The credentials file goes to a private
# directory there, as is: it is read literally on both sides.
REMOTE_DIR='~/treelogy-migrate'
remote() {
  load_env
  vps "umask 077; mkdir -p $REMOTE_DIR && chmod 700 $REMOTE_DIR && cat > $REMOTE_DIR/creds.env" < "$ENV_FILE"
  scp -q "$HERE/remote.sh" "$HERE/fingerprint.sql" "$HOST:treelogy-migrate/" 2>/dev/null
  vps "bash $REMOTE_DIR/remote.sh $1"
}

# Units on the VPS that read either env file (omnichannel and finance), as "name.service".
writer_units() {
  vps 'cd /etc/systemd/system && grep -lE "EnvironmentFile=-?/etc/(treelogy/env|treelogy-finance/api.env)" *.service | sort'
}

cmd_preflight() {
  load_env
  say "Tools"
  "$PGBIN/pg_dump" --version; "$PGBIN/psql" --version
  say "Old project (Sydney)"
  pold -At -c "select 'connected as ' || current_user || ' · ' || version()" -c "select 'size ' || pg_size_pretty(pg_database_size(current_database()))"
  say "New project (Singapore)"
  pnew -At -c "select 'connected as ' || current_user || ' · ' || version()" \
           -c "select 'public tables: ' || count(*) from pg_tables where schemaname = 'public'" \
           -c "select 'auth users: ' || count(*) from auth.users" \
           -c "select 'extensions: ' || string_agg(extname, ', ' order by extname) from pg_extension"
  [[ -n "${NEW_SECRET_KEY:-}" ]] && [[ "$NEW_SECRET_KEY" == sb_secret_* ]] && echo "NEW_SECRET_KEY: present (sb_secret_…)" || echo "NEW_SECRET_KEY: MISSING (needed by prepare-env)"
  say "New project: JWT signing keys (the finance API needs ES256)"
  curl -s -m 15 "https://$NEW_REF.supabase.co/auth/v1/.well-known/jwks.json" | grep -q '"crv":"P-256"' && echo "ES256 key published" || die "no ES256 key on the new project"
  say "VPS units that use the database"
  writer_units | while read -r u; do printf '  %-30s %s\n' "$u" "$(vps systemctl is-active "$u" || true)"; done
}

# fin_app's password lives in backend/.env (and the same value in the VPS api.env). Only its
# SCRAM verifier is sent to the database, never the password itself.
fin_app_verifier() {
  node -e '
    const crypto = require("crypto");
    const line = require("fs").readFileSync(process.argv[1], "utf8").split("\n").find(l => l.startsWith("DATABASE_URL="));
    const pw = decodeURIComponent(new URL(line.slice(13)).password);
    const salt = crypto.randomBytes(16), it = 4096;
    const salted = crypto.pbkdf2Sync(pw, salt, it, 32, "sha256");
    const clientKey = crypto.createHmac("sha256", salted).update("Client Key").digest();
    const storedKey = crypto.createHash("sha256").update(clientKey).digest();
    const serverKey = crypto.createHmac("sha256", salted).update("Server Key").digest();
    process.stdout.write(`SCRAM-SHA-256$${it}:${salt.toString("base64")}$${storedKey.toString("base64")}:${serverKey.toString("base64")}`);
  ' "$ROOT/backend/.env"
}

# Tables created by the restore pick up Supabase's default grants to anon and authenticated,
# which the old project had revoked table by table. pg_dump only writes the GRANTs that differ
# from an owner-only ACL, so it never says "revoke". Start the API roles from nothing on every
# table and replay the dump's own table GRANT/REVOKE lines, so the result is the old ACL exactly.
table_acl() {
  echo "revoke all on all tables in schema public from anon, authenticated;"
  grep -E '^(GRANT|REVOKE) .* ON TABLE ' "$WORK/schema.sql"
}

copy_schema() {
  local tables
  tables=$(pnew -At -c "select count(*) from pg_tables where schemaname = 'public'")
  [[ "$tables" == 0 ]] || die "the new project already has $tables public tables; schema copy runs only once (use: copy)"

  say "Schema: dump from OLD"
  dump_retry "$WORK/schema.raw.sql" --schema-only --no-owner -n public -n supabase_migrations
  # The new project already has the public schema and Supabase's own default privileges.
  grep -vE '^(CREATE SCHEMA public;|COMMENT ON SCHEMA public |ALTER DEFAULT PRIVILEGES FOR ROLE supabase_admin)' \
    "$WORK/schema.raw.sql" > "$WORK/schema.sql"

  say "Schema: role fin_app, then everything else, in one transaction"
  {
    echo "do \$\$ begin if not exists (select 1 from pg_roles where rolname = 'fin_app') then create role fin_app login noinherit; end if; end \$\$;"
    echo "grant authenticated to fin_app;"
    echo "alter role fin_app set statement_timeout = '20s';"
    echo "alter role fin_app set idle_in_transaction_session_timeout = '30s';"
    echo "alter role fin_app set lock_timeout = '8s';"
    echo "alter role fin_app password '$(fin_app_verifier)';"
    # The old project revoked the default EXECUTE for API roles on new functions; pg_dump
    # only emits default-privilege GRANTs, so restore the revoke before any function exists.
    echo "alter default privileges for role postgres in schema public revoke execute on functions from anon, authenticated;"
  } > "$WORK/roles.sql"
  table_acl > "$WORK/acl.sql"
  pnew --single-transaction -f "$WORK/roles.sql" -f "$WORK/schema.sql" -f "$WORK/acl.sql"
  echo "schema loaded: $(pnew -At -c "select count(*) from pg_tables where schemaname = 'public'") public tables"
}

cmd_verify() { remote verify; }

# Kept for a laptop-side check when the VPS is unreachable; slower, same result.
cmd_verify_local() {
  load_env
  say "Fingerprint OLD vs NEW (from the laptop)"
  pold -At -f "$HERE/fingerprint.sql" > "$WORK/fp.old"
  pnew -At -f "$HERE/fingerprint.sql" > "$WORK/fp.new"
  echo "  items: old $(wc -l < "$WORK/fp.old" | tr -d ' ') · new $(wc -l < "$WORK/fp.new" | tr -d ' ')"
  echo "  rows : old $(grep -c '^rows|' "$WORK/fp.old") tables, $(awk -F'|' '/^rows\|/{s+=$3} END{print s}' "$WORK/fp.old") rows · new $(grep -c '^rows|' "$WORK/fp.new") tables, $(awk -F'|' '/^rows\|/{s+=$3} END{print s}' "$WORK/fp.new") rows"
  if diff -u "$WORK/fp.old" "$WORK/fp.new" > "$WORK/fp.diff"; then
    echo "IDENTICAL: schema, grants, roles and every row count match"
  else
    echo "DIFFERENCES (- old, + new):"; grep -E '^[-+][^-+]' "$WORK/fp.diff" | head -60
    return 1
  fi
}

cmd_rehearse() {
  load_env
  if [[ "$(pnew -At -c "select count(*) from pg_tables where schemaname = 'public'")" == 0 ]]; then copy_schema; else echo "schema already loaded in NEW"; fi
  remote copy
  # The live system keeps writing during a rehearsal, so row differences in busy tables are
  # expected here; schema, grants and roles must already match.
  remote verify || echo "(rehearsal: differences in busy tables are expected while the old project is live)"
  say "Finance login role on the new pooler"
  local url; url=$(grep '^DATABASE_URL=' "$ROOT/backend/.env" | cut -d= -f2- | sed -e "s/fin_app\.$OLD_REF/fin_app.$NEW_REF/" -e "s/$OLD_POOLER/$NEW_POOLER/")
  "$PGBIN/psql" "$url" -X -At -c "select 'fin_app ok via ' || current_setting('application_name', true) || ' · ' || current_user" 2>&1 | sed -E 's#postgres(ql)?://[^ ]*#<url>#g'
}

cmd_copy() { remote copy; }

cmd_prepare_env() {
  load_env
  [[ "${NEW_SECRET_KEY:-}" == sb_secret_* ]] || die "NEW_SECRET_KEY (sb_secret_…) missing in $ENV_FILE"
  say "Writing /etc/treelogy/env.sg and /etc/treelogy-finance/api.env.sg on the VPS (not active yet)"
  scp -q "$HERE/prepare_env.py" "$HOST:/tmp/tfinance-prepare-env.py" 2>/dev/null
  # The secret travels on stdin, never on a command line.
  printf '%s' "$NEW_SECRET_KEY" | vps "sudo python3 /tmp/tfinance-prepare-env.py '$OLD_REF' '$NEW_REF' '$OLD_POOLER' '$NEW_POOLER' '$NEW_PUBLISHABLE_KEY'; rm -f /tmp/tfinance-prepare-env.py"
}

cmd_freeze() {
  say "Stopping every writer on the VPS"
  local units list stop; units=$(writer_units | tr '\n' ' ')
  # DRY_RUN=1 shows what would be stopped without touching anything.
  if [[ -n "${DRY_RUN:-}" ]]; then list=/var/tmp/treelogy-freeze.dryrun; stop="echo [dry-run] would stop"; else list=$FREEZE_LIST; stop="sudo systemctl stop"; fi
  # Recorded for restart: timers, and long-running services. One-shot jobs that happen to be
  # running are stopped but not restarted (their timer brings them back on schedule).
  vps "set -e; : > $list
    for t in $EXTRA_TIMERS \$(for u in $units; do [ -f /etc/systemd/system/\${u%.service}.timer ] && echo \${u%.service}.timer; done); do
      if systemctl is-active --quiet \$t; then $stop \$t && echo \$t >> $list && echo \"  stopped \$t\"; fi
    done
    for u in $units; do
      state=\$(systemctl is-active \$u || true)
      case \$state in active|activating|reloading)
        $stop \$u
        if [ \"\$(systemctl show -p Type --value \$u)\" = simple ]; then echo \$u >> $list; fi
        echo \"  stopped \$u (\$state)\";;
      esac
    done
    echo \"  recorded \$(wc -l < $list) units for restart in $list\""
  say "Anything still running that writes? (should list nothing)"
  vps "for u in $units; do s=\$(systemctl is-active \$u || true); case \$s in active|activating) echo \"  STILL RUNNING: \$u\";; esac; done; true"
}

start_frozen() {
  vps "set -e; [ -s $FREEZE_LIST ] || { echo 'nothing recorded in $FREEZE_LIST'; exit 0; }
    # Long-running services first, timers last.
    for u in \$(grep '\.service$' $FREEZE_LIST); do sudo systemctl start \$u && echo \"  started \$u\"; done
    for t in \$(grep '\.timer$' $FREEZE_LIST); do sudo systemctl start \$t && echo \"  started \$t\"; done"
}

cmd_switch() {
  say "Gate: services frozen, then a verify that came back IDENTICAL"
  vps "set -e; [ -s $FREEZE_LIST ] || { echo 'not frozen: run freeze first'; exit 1; }
    v=$REMOTE_DIR/verified; [ -f \$v ] || { echo 'no IDENTICAL verify on record: run copy + verify'; exit 1; }
    [ \$(cat \$v) -ge \$(stat -c %Y $FREEZE_LIST) ] || { echo 'the last IDENTICAL verify is older than the freeze: run copy + verify'; exit 1; }
    echo '  frozen, and verified IDENTICAL after the freeze'"
  # Written now, from the live files, rather than hours earlier: the omnichannel env also carries
  # marketplace tokens, and a copy taken before a token refresh would put the old ones back.
  cmd_prepare_env
  say "Activating the Singapore env files (Sydney copies kept as *.bak-<time>-sydney)"
  vps "set -e; ts=\$(date +%Y%m%d%H%M%S)
    # /etc/treelogy-finance is not readable by the ssh user: every test goes through sudo, and
    # both files are checked before either is touched, so a switch never stops half way.
    for f in /etc/treelogy/env /etc/treelogy-finance/api.env; do
      sudo test -s \$f.sg || { echo \"missing \$f.sg (run prepare-env)\"; exit 1; }
    done
    for f in /etc/treelogy/env /etc/treelogy-finance/api.env; do
      sudo cp -p \$f \$f.bak-\$ts-sydney && sudo cp -p \$f.sg \$f && echo \"  \$f -> Singapore\"
    done"
  say "Starting what freeze stopped"
  start_frozen
  cmd_smoke
}

cmd_smoke() {
  say "Smoke checks"
  vps 'for i in $(seq 1 30); do curl -fsS -m 3 http://127.0.0.1:3500/readyz >/dev/null 2>&1 && break; sleep 1; done
    echo "  finance api readyz : $(curl -s -m 5 -o /dev/null -w %{http_code} http://127.0.0.1:3500/readyz)"
    echo "  finance web        : $(curl -s -m 5 -o /dev/null -w %{http_code} http://127.0.0.1:3510/masuk)"
    echo "  omnichannel :3000  : $(curl -s -m 5 -o /dev/null -w %{http_code} http://127.0.0.1:3000/)"
    echo "  finance api uses   : $(sudo grep -oE "^SUPABASE_URL=https://[a-z]+" /etc/treelogy-finance/api.env | cut -d/ -f3)"
    echo "  omnichannel uses   : $(sudo grep -oE "^SUPABASE_URL=https://[a-z]+" /etc/treelogy/env | cut -d/ -f3)"
    echo "  recent errors (finance api / omnichannel):"
    sudo journalctl -u treelogy-finance-api -u treelogy --since "-3min" --no-pager -o cat | sed "s/\x1b\[[0-9;]*m//g" | grep -iE "error|fail|refused|denied" | tail -8 | sed "s/^/    /"'
  printf '  public site        : %s\n' "$(curl -s -m 10 -o /dev/null -w '%{http_code}' https://finance.treelogy-services.my.id/masuk)"
}

cmd_catchup() {
  local from; from=$(TZ=Asia/Jakarta date -v-7d +%F 2>/dev/null || TZ=Asia/Jakarta date -d '7 days ago' +%F)
  say "Re-reading orders since $from from every marketplace into the NEW project"
  # Same user, directory and env file as the omnichannel jobs. Writes are keyed on
  # (channel, id) and the newest read wins, so this only adds or refreshes, never duplicates.
  vps "sudo systemd-run --quiet --wait --pipe --collect --unit=treelogy-migrate-catchup \
         -p User=treelogy -p Group=treelogy -p WorkingDirectory=/opt/treelogy/app \
         -p EnvironmentFile=/etc/treelogy/env -p Environment=NODE_ENV=production \
         /usr/bin/node bin/tts.mjs db:backfill --from=$from --yes"
}

cmd_cleanup() {
  say "Removing migration credentials and dumps"
  vps "rm -rf $REMOTE_DIR /var/tmp/treelogy-freeze.dryrun && sudo rm -f /etc/treelogy/env.sg /etc/treelogy-finance/api.env.sg && echo '  VPS: ~/treelogy-migrate and the .sg env files removed'"
  rm -rf "$WORK" && echo "  laptop: $WORK removed"
  echo "  keep $ENV_FILE until the old project is paused, then delete it"
}

cmd_rollback() {
  say "Rolling back to the Sydney project"
  vps "set -e
    for f in /etc/treelogy/env /etc/treelogy-finance/api.env; do
      b=\$(sudo sh -c \"ls -1t \$f.bak-*-sydney 2>/dev/null\" | head -1)
      [ -n \"\$b\" ] || { echo \"no Sydney backup for \$f\"; exit 1; }
      sudo cp -p \$b \$f && echo \"  \$f <- \$b\"
    done
    sudo systemctl restart treelogy-finance-api treelogy && echo '  restarted treelogy-finance-api, treelogy'"
  start_frozen || true
  cmd_smoke
}

case "${1:-}" in
  preflight)   cmd_preflight ;;
  rehearse)    cmd_rehearse ;;
  prepare-env) cmd_prepare_env ;;
  freeze)      cmd_freeze ;;
  copy)        cmd_copy ;;
  verify)      cmd_verify ;;
  switch)      cmd_switch ;;
  smoke)       cmd_smoke ;;
  rollback)    cmd_rollback ;;
  catchup)     cmd_catchup ;;
  cleanup)     cmd_cleanup ;;
  verify-local) cmd_verify_local ;;
  *) sed -n '2,28p' "$0"; exit 2 ;;
esac
