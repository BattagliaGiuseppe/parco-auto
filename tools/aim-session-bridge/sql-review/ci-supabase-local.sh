#!/usr/bin/env bash
# Local Supabase only. Never link a hosted project or copy production data.
set -euo pipefail
if [ "$PGHOST" != 127.0.0.1 ] || [ "$PGDATABASE" != aim_bridge_ci ] || [ "$PGUSER" != postgres ] || [ "${GITHUB_ACTIONS:-}" != true ]; then
 echo "Refusing to run outside disposable GitHub CI"; exit 1
fi
root="$PWD"
tmp=$(mktemp -d)
cli() { npx --yes supabase@2.83.2 "$@"; }
cleanup() {
 (cd "$tmp" && cli stop --no-backup >/dev/null 2>&1) || true
 rm -rf "$tmp"
}
trap cleanup EXIT
PGDATABASE=aim_bridge_install_ci pg_dump --schema=public --no-owner --no-comments |
 sed '/^CREATE SCHEMA public;$/d' >"$tmp/synthetic.sql"
cd "$tmp"
unset SUPABASE_ACCESS_TOKEN SUPABASE_DB_PASSWORD SUPABASE_PROJECT_ID
cli --version
cli init
cli start --help >/dev/null
cli start >"$tmp/start.log" 2>&1 || { echo "Local Supabase startup failed"; exit 1; }
cli status -o json >"$tmp/status.json"
node -e 'const s=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8")); const u=new URL(s.DB_URL); if(!["localhost","127.0.0.1"].includes(u.hostname)||u.port!=="54322")throw Error("Non-local database"); process.stdout.write(s.DB_URL)' "$tmp/status.json" >"$tmp/db-url"
db=$(cat "$tmp/db-url")
psql "$db" -X -v ON_ERROR_STOP=1 -c 'create extension if not exists pgcrypto with schema extensions;'
psql "$db" -X -v ON_ERROR_STOP=1 --single-transaction -f "$tmp/synthetic.sql" >"$tmp/restore.log"
psql "$db" -X -v ON_ERROR_STOP=1 -c "notify pgrst, 'reload schema';"
cd "$root"
node tools/aim-session-bridge/tests/ci-supabase-auth-api.mjs "$tmp/status.json"
echo 'PASS local Supabase Auth and PostgREST API acceptance'
