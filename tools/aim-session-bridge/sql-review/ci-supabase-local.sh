#!/usr/bin/env bash
# Local Supabase only. Never link a hosted project or copy production data.
set -euo pipefail
if [ "$PGHOST" != 127.0.0.1 ] || [ "$PGDATABASE" != aim_bridge_ci ] || [ "$PGUSER" != postgres ] || [ "${GITHUB_ACTIONS:-}" != true ]; then
 echo "Refusing to run outside disposable GitHub CI"; exit 1
fi
root="$PWD"
tmp=$(mktemp -d)
cli() { npx --yes supabase@2.122.1 "$@"; }
web_pid=""
cleanup() {
 if [ -n "$web_pid" ]; then kill "$web_pid" 2>/dev/null || true; wait "$web_pid" 2>/dev/null || true; fi
 (cd "$tmp" && cli stop --no-backup >/dev/null 2>&1) || true
 rm -rf "$tmp"
}
trap cleanup EXIT
PGDATABASE=aim_bridge_install_ci pg_dump --schema=public --no-owner --no-comments |
 sed '/^CREATE SCHEMA public;$/d' >"$tmp/synthetic.sql"
cd "$tmp"
unset SUPABASE_ACCESS_TOKEN SUPABASE_DB_PASSWORD SUPABASE_PROJECT_ID
npm view supabase@2.122.1 version | grep -Fx 2.122.1
cli --version
cli init
cli start --help >/dev/null
cli start >"$tmp/start.log" 2>&1 || { echo "Local Supabase startup failed"; grep -Ei "error|failed|no space|unhealthy|timeout|pull access|not found" "$tmp/start.log" | cut -c1-300 | tail -40 || true; exit 1; }
cli status -o json >"$tmp/status.json"
node -e 'const s=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8")); const u=new URL(s.DB_URL); if(!["localhost","127.0.0.1"].includes(u.hostname)||u.port!=="54322")throw Error("Non-local database"); process.stdout.write(s.DB_URL)' "$tmp/status.json" >"$tmp/db-url"
db=$(cat "$tmp/db-url")
psql "$db" -X -v ON_ERROR_STOP=1 <<'SQL'
create extension if not exists pgcrypto with schema extensions;
-- Supabase's default API grants differ from vanilla PostgreSQL. Reproduce
-- the fixture's explicit grants, not implicit grants on newly restored tables.
alter default privileges for role postgres in schema public revoke all on tables from anon,authenticated,service_role;
alter default privileges for role postgres in schema public revoke all on sequences from anon,authenticated,service_role;
alter default privileges for role postgres in schema public revoke execute on functions from anon,authenticated,service_role;
SQL
psql "$db" -X -v ON_ERROR_STOP=1 --single-transaction -f "$tmp/synthetic.sql" >"$tmp/restore.log"
psql "$db" -X -v ON_ERROR_STOP=1 -f "$root/tools/aim-session-bridge/sql-review/ci-install-postflight.sql"
psql "$db" -X -v ON_ERROR_STOP=1 --single-transaction -f "$root/tools/aim-session-bridge/sql-review/ci-local-resolver-parity.sql"
psql "$db" -X -v ON_ERROR_STOP=1 -c "notify pgrst, 'reload schema';"
cd "$root"
# Run the actual application routes against only the disposable local API.
npm ci --no-audit --no-fund
export NEXT_TELEMETRY_DISABLED=1
export NEXT_PUBLIC_SUPABASE_URL=$(node -e 'const s=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8")); const u=new URL(s.API_URL); if(!["localhost","127.0.0.1"].includes(u.hostname)||u.port!=="54321")throw Error("Non-local API"); process.stdout.write(u.origin)' "$tmp/status.json")
export NEXT_PUBLIC_SUPABASE_ANON_KEY=$(node -e 'const s=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8")); if(!s.ANON_KEY)throw Error("Missing local key"); process.stdout.write(s.ANON_KEY)' "$tmp/status.json")
export MM_CI_WEB_URL=http://127.0.0.1:3100
node node_modules/next/dist/bin/next dev --hostname 127.0.0.1 --port 3100 >"$tmp/web.log" 2>&1 &
web_pid=$!
ready=false
for attempt in $(seq 1 60); do
 if curl --silent --fail --max-time 10 "$MM_CI_WEB_URL/api/connected/bridge-ingest" >"$tmp/web-contract.json"; then ready=true; break; fi
 if ! kill -0 "$web_pid" 2>/dev/null; then break; fi
 sleep 2
done
if [ "$ready" != true ]; then echo "Local WebApp endpoint startup failed"; exit 1; fi
node tools/aim-session-bridge/tests/ci-supabase-auth-api.mjs "$tmp/status.json"
echo 'PASS local Supabase Auth and PostgREST API acceptance'
