#!/usr/bin/env bash
# Builds both halves on this machine and installs them on the VPS.
#
#   deploy/deploy.sh            build, upload, restart, health-check
#   deploy/deploy.sh --setup    first time only: user, directories, units, nginx site, TLS
#
# Requires: ssh host alias "treelogy-vps" with sudo, cargo-zigbuild + zig (cross-compiles
# the API for Linux), Node. The server needs no compiler and no source code.
set -euo pipefail

HOST="${DEPLOY_HOST:-treelogy-vps}"
DOMAIN="${DEPLOY_DOMAIN:-finance.treelogy-services.my.id}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TARGET="x86_64-unknown-linux-gnu"
REMOTE=/opt/treelogy-finance
SETUP=0
[[ "${1:-}" == "--setup" ]] && SETUP=1

say() { printf '\n== %s\n' "$*"; }
# Uploads are idempotent, so a dropped connection is simply tried again.
retry() { local n; for n in 1 2 3; do "$@" && return 0; echo "attempt $n failed, retrying"; sleep 3; done; return 1; }

say "Checks before building"
(cd "$ROOT/backend" && cargo fmt --check && cargo clippy --release -- -D warnings && cargo test --quiet)
(cd "$ROOT/web" && npx astro check && npx vitest run)

say "Building the API for $TARGET"
(cd "$ROOT/backend" && cargo zigbuild --release --target "$TARGET")
BIN="$ROOT/backend/target/$TARGET/release/treelogy-finance-api"

say "Building the web app"
(cd "$ROOT/web" && rm -rf dist && npx astro build)
# Pre-compressed copies for nginx's gzip_static.
find "$ROOT/web/dist/client/_astro" -type f \( -name '*.js' -o -name '*.css' -o -name '*.svg' \) -exec gzip -9 -k -f {} +

if (( SETUP )); then
  say "First-time setup on $HOST"
  [[ -f "$ROOT/backend/.env" ]] || { echo "backend/.env is missing (run: npm run db:credentials)"; exit 1; }
  # Production settings: the database URL and keys from backend/.env, server-side values fixed here.
  ENVFILE="$(mktemp)"; trap 'rm -f "$ENVFILE"' EXIT
  grep -E '^(DATABASE_URL|SUPABASE_URL|SUPABASE_PUBLISHABLE_KEY|CACHE_HOOK_SECRET)=' "$ROOT/backend/.env" > "$ENVFILE"
  cat >> "$ENVFILE" <<'ENV'
BIND_ADDR=127.0.0.1:3500
DB_MAX_CONNECTIONS=8
DB_MIN_CONNECTIONS=8
DB_SINGLE_ROUND_TRIP=true
SYNC_INTERVAL_SECS=300
CACHE_TTL_SECS=600
ENV
  scp -q "$ENVFILE" "$HOST:/tmp/tfinance-api.env"
  scp -q "$ROOT"/deploy/treelogy-finance-{api,web}.service "$ROOT/deploy/nginx-finance.conf" "$ROOT/deploy/nginx-tfinance-proxy.conf" "$HOST:/tmp/"
  ssh "$HOST" "DOMAIN='$DOMAIN' bash -s" <<'REMOTE_SETUP'
set -euo pipefail
id tfinance >/dev/null 2>&1 || sudo useradd --system --no-create-home --shell /usr/sbin/nologin tfinance
sudo install -d -o root -g root -m 755 /opt/treelogy-finance /opt/treelogy-finance/api /opt/treelogy-finance/web
sudo install -d -o root -g tfinance -m 750 /etc/treelogy-finance
sudo install -o root -g tfinance -m 640 /tmp/tfinance-api.env /etc/treelogy-finance/api.env && rm -f /tmp/tfinance-api.env
sudo install -m 644 /tmp/treelogy-finance-api.service /tmp/treelogy-finance-web.service /etc/systemd/system/
sudo install -m 644 /tmp/nginx-tfinance-proxy.conf /etc/nginx/snippets/tfinance-proxy.conf
if [[ ! -e /etc/nginx/sites-available/$DOMAIN ]]; then
  sudo install -m 644 /tmp/nginx-finance.conf /etc/nginx/sites-available/$DOMAIN
  sudo ln -sf /etc/nginx/sites-available/$DOMAIN /etc/nginx/sites-enabled/$DOMAIN
fi
rm -f /tmp/treelogy-finance-*.service /tmp/nginx-finance.conf /tmp/nginx-tfinance-proxy.conf
sudo systemctl daemon-reload
sudo systemctl enable treelogy-finance-api treelogy-finance-web >/dev/null
REMOTE_SETUP
fi

say "Uploading"
retry rsync -az --partial --delete "$ROOT/web/dist/" "$HOST:/tmp/tfinance-web-dist/"
retry rsync -az --partial "$ROOT/web/package.json" "$ROOT/web/package-lock.json" "$HOST:/tmp/tfinance-web-pkg/"
retry rsync -az --partial "$BIN" "$HOST:/tmp/treelogy-finance-api.new"

say "Installing and restarting"
ssh "$HOST" 'bash -s' <<'REMOTE_INSTALL'
set -euo pipefail
R=/opt/treelogy-finance
# Runtime dependencies of the server bundle, exactly as locked.
sudo install -m 644 /tmp/tfinance-web-pkg/package.json /tmp/tfinance-web-pkg/package-lock.json $R/web/
if ! sudo cmp -s $R/web/package-lock.json $R/web/.installed-lock 2>/dev/null; then
  (cd $R/web && sudo npm ci --omit=dev --ignore-scripts --no-audit --no-fund >/dev/null)
  sudo cp $R/web/package-lock.json $R/web/.installed-lock
fi
sudo rsync -a --delete /tmp/tfinance-web-dist/ $R/web/dist/
sudo install -m 755 /tmp/treelogy-finance-api.new $R/api/treelogy-finance-api.new
[[ -e $R/api/treelogy-finance-api ]] && sudo cp -p $R/api/treelogy-finance-api $R/api/treelogy-finance-api.prev
sudo mv $R/api/treelogy-finance-api.new $R/api/treelogy-finance-api
rm -rf /tmp/tfinance-web-dist /tmp/tfinance-web-pkg /tmp/treelogy-finance-api.new
# Inviting users by email needs the project's secret key (one-time links) and an SMTP
# account. Both already live in omnichannel's environment on this server; copy what the
# API's environment lacks, server-side, so no secret passes through the laptop.
API_ENV=/etc/treelogy-finance/api.env
OMNI_ENV=/etc/treelogy/env
for key in SUPABASE_SECRET_KEY SMTP_HOST SMTP_PORT SMTP_USER SMTP_PASS; do
  if ! sudo grep -q "^$key=" $API_ENV && sudo grep -q "^$key=" $OMNI_ENV; then
    sudo grep -m1 "^$key=" $OMNI_ENV | sudo tee -a $API_ENV >/dev/null
    echo "api.env: added $key"
  fi
done
if ! sudo grep -q '^SMTP_FROM=' $API_ENV && sudo grep -q '^SMTP_USER=' $API_ENV; then
  user=$(sudo grep -m1 '^SMTP_USER=' $API_ENV | cut -d= -f2- | tr -d "\"'")
  echo "SMTP_FROM=Treelogy Finance <$user>" | sudo tee -a $API_ENV >/dev/null
  echo "api.env: added SMTP_FROM"
fi
sudo systemctl restart treelogy-finance-api
sudo systemctl restart treelogy-finance-web
REMOTE_INSTALL

say "nginx"
ssh "$HOST" "DOMAIN='$DOMAIN' bash -s" <<'REMOTE_NGINX'
set -euo pipefail
if sudo nginx -t 2>/tmp/tfinance-nginx-test.log; then
  sudo systemctl reload nginx
  echo "configuration valid, reloaded"
else
  # Never leave a broken site enabled: the next reload would take every other site down with it.
  # The error does not always name the file, so disable ours and test again to see whose fault it is.
  cat /tmp/tfinance-nginx-test.log
  sudo rm -f "/etc/nginx/sites-enabled/$DOMAIN"
  if sudo nginx -t 2>/dev/null; then
    echo "the finance site was the cause and has been disabled; nginx was NOT reloaded"
  else
    sudo ln -sf "/etc/nginx/sites-available/$DOMAIN" "/etc/nginx/sites-enabled/$DOMAIN"
    echo "nginx was already failing its test before this site; left as it was, NOT reloaded"
  fi
  exit 1
fi
REMOTE_NGINX

if (( SETUP )); then
  say "TLS certificate"
  # Uses the Let's Encrypt account already registered on this server.
  ssh "$HOST" "sudo certbot --nginx -d '$DOMAIN' --non-interactive --redirect 2>&1 | tail -6 || true"
fi

say "Health"
ssh "$HOST" 'for i in $(seq 1 20); do curl -fsS -m 3 http://127.0.0.1:3500/readyz >/dev/null 2>&1 && break; sleep 1; done
printf "api  : %s\n" "$(curl -s -m 5 -o /dev/null -w "%{http_code}" http://127.0.0.1:3500/readyz)"
printf "web  : %s\n" "$(curl -s -m 5 -o /dev/null -w "%{http_code}" http://127.0.0.1:3510/masuk)"
systemctl is-active treelogy-finance-api treelogy-finance-web | paste -sd" " -'
printf 'site : %s\n' "$(curl -s -m 10 -o /dev/null -w '%{http_code}' "https://$DOMAIN/masuk")"
echo "Rollback of the API binary: sudo mv $REMOTE/api/treelogy-finance-api.prev $REMOTE/api/treelogy-finance-api && sudo systemctl restart treelogy-finance-api"
