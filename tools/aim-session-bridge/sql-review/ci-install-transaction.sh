#!/usr/bin/env bash
# Atomic installation rehearsal on a NEW local CI database only.
set -euo pipefail
if [ "${PGHOST:-}" != "127.0.0.1" ] || [ "${PGDATABASE:-}" != "aim_bridge_ci" ] || [ "${PGUSER:-}" != "postgres" ]; then
  echo "Refusing to run outside disposable local CI"; exit 1
fi
root=tools/aim-session-bridge/sql-review
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
createdb aim_bridge_install_ci
export PGDATABASE=aim_bridge_install_ci
# Reuse only baseline fixture definitions; cluster roles already exist.
sed '/^create role /d' "$root/ci-fixture.sql" >"$tmp/baseline.sql"
for name in ci-historical-hours ci-attempt-journal ci-manual-accounting ci-manual-aim-reconciliation ci-mapping-guard; do
  awk '/^\\ir /{exit}{print}' "$root/$name.sql" >>"$tmp/baseline.sql"
done
awk '/^-- Actual normal automatic reconciliation/{exit}{print}' "$root/ci-baseline-function-parity.sql" |
 sed 's/create trigger ci_default_driver /create trigger trg_connected_default_driver /;s/create trigger ci_hybrid_overlap /create trigger trg_guard_hybrid_session_overlap /' >>"$tmp/baseline.sql"
psql -X -v ON_ERROR_STOP=1 -f "$tmp/baseline.sql"
psql -X -v ON_ERROR_STOP=1 -f supabase/migrations/20260920152808_p2_9_5_2_4_bridge_multicar_ingest.sql
psql -X -v ON_ERROR_STOP=1 -f "$root/ci-install-baseline-functions.sql"
# Resolver remains a synthetic credential-derived routing fixture.
psql -X -v ON_ERROR_STOP=1 <<'SQL'
alter function public.resolve_connected_bridge_route(text,jsonb) rename to ci_resolve_legacy;
create function public.resolve_connected_bridge_route(p_key text,p_identity jsonb)
returns jsonb language sql as $$
 select public.ci_resolve_legacy(p_key,p_identity)||jsonb_build_object('bridge_id',
 (select bridge_id from public.connected_bridge_keys where key_hash=encode(extensions.digest(p_key,'sha256'),'hex') limit 1))
$$;
SQL
psql -X -At -F '|' -v ON_ERROR_STOP=1 -f "$root/staging-baseline-preflight.sql" >"$tmp/preflight"
cat "$tmp/preflight"
test "$(wc -l <"$tmp/preflight")" -eq 43
if grep -Ev '^[^|]+\|[^|]+\|ok\|' "$tmp/preflight"; then echo 'Preflight failed'; exit 1;fi
files=()
for name in dedup historical_hours attempt_journal hours_preview manual_ledger manual_reversal manual_accounting reconciliation_intent reconciliation_apply reconciliation_ingest mapping_guard; do
 files+=(-f "$root/p2_9_5_3_4_${name}_candidate.sql")
done
schema_dump() {
 pg_dump --schema-only --no-owner --no-comments |
  sed '/^\\restrict /d;/^\\unrestrict /d'
}
schema_dump >"$tmp/before"
# Intentional error AFTER all eleven candidates and their postconditions.
if psql -X -v ON_ERROR_STOP=1 --single-transaction "${files[@]}" -f "$root/ci-install-postflight.sql" -c 'select 1/0;' >"$tmp/rollback" 2>&1; then
 echo "Expected forced failure"; exit 1
fi
grep -F 'division by zero' "$tmp/rollback" || { cat "$tmp/rollback"; exit 1; }
schema_dump >"$tmp/after"
diff -u "$tmp/before" "$tmp/after"
echo 'PASS all eleven candidate SQL files executed and fully rolled back to baseline DDL/ACLs'
psql -X -v ON_ERROR_STOP=1 --single-transaction "${files[@]}" -f "$root/ci-install-postflight.sql"
psql -X -v ON_ERROR_STOP=1 -f "$root/ci-install-smoke.sql"
echo 'PASS atomic install and reconciliation smoke on fresh isolated database'
