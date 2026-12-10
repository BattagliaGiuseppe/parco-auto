#!/usr/bin/env bash
# Run only against the disposable CI database. No production credentials.
set -euo pipefail
: "PGDATABASE"
if [ "$PGDATABASE" != "aim_bridge_ci" ] || [ "$PGHOST" != "127.0.0.1" ]; then
  echo "Refusing to run outside disposable local CI database"; exit 1
fi
root=tools/aim-session-bridge/sql-review
psql -X -v ON_ERROR_STOP=1 -f "$root/ci-fixture.sql"
psql -X -v ON_ERROR_STOP=1 -f supabase/migrations/20260920152808_p2_9_5_2_4_bridge_multicar_ingest.sql
psql -X -v ON_ERROR_STOP=1 -f "$root/p2_9_5_3_4_dedup_candidate.sql"

# Two genuine independent database connections with different bridge keys.
# One canonical identity, two distinct source hashes. Actual routed ingest,
# with a deliberately slow simulated hours writer, widens the race window.
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
call_ingest() {
  local key="$1" raw="$2" canonical="$3" started="$4"
  psql -X -v ON_ERROR_STOP=1 -At -v key="$key" -v raw="$raw" -v canonical="$canonical" -v started="$started" <<'SQL'
set role anon;
select (public.ingest_connected_session_from_bridge(
 :'key',public.ci_identity(:'started'::timestamptz,repeat(:'raw',64)),
 'aim-xrk:'||repeat(:'canonical',64),
 public.ci_payload(:'started'::timestamptz,repeat(:'raw',64),repeat(:'canonical',64))
)->>'duplicate');
SQL
}
call_ingest fixture-team1-bridge-A-key a b '2026-06-14 09:09:12+00' >"$tmp/a" &
a=$!
call_ingest fixture-team1-bridge-B-key b b '2026-06-14 09:09:12+00' >"$tmp/b" &
b=$!
wait "$a"
wait "$b"
test "$(cat "$tmp/a" "$tmp/b" | grep -E '^(true|false)$' | sort | tr '\n' ' ')" = "false true "
psql -X -v ON_ERROR_STOP=1 -f "$root/ci-assertions.sql"
echo "PASS concurrent XRZ/XRK, team isolation, legacy guard, authorization, policy and single hours application"
psql -X -v ON_ERROR_STOP=1 -f "$root/ci-historical-hours.sql"
psql -X -v ON_ERROR_STOP=1 -f "$root/ci-attempt-journal.sql"
psql -X -v ON_ERROR_STOP=1 -f "$root/ci-manual-turn-review.sql"
psql -X -v ON_ERROR_STOP=1 -f "$root/ci-hours-preview.sql"
psql -X -v ON_ERROR_STOP=1 -f "$root/ci-manual-accounting.sql"
psql -X -v ON_ERROR_STOP=1 -f "$root/ci-manual-reversal.sql"
psql -X -v ON_ERROR_STOP=1 -f "$root/ci-manual-edit-delete.sql"
psql -X -v ON_ERROR_STOP=1 -f "$root/ci-manual-aim-reconciliation.sql"
psql -X -v ON_ERROR_STOP=1 -f "$root/ci-manual-aim-protection.sql"
psql -X -v ON_ERROR_STOP=1 -f "$root/ci-manual-aim-concurrency.sql"
psql -X -v ON_ERROR_STOP=1 -At -c "select public.ci_race_manual()" >"$tmp/manual" &
manual=$!
psql -X -v ON_ERROR_STOP=1 -At -c "select public.ci_race_bridge()" >"$tmp/bridge" &
bridge=$!
wait "$manual"
wait "$bridge"
outcome="$(cat "$tmp/manual" "$tmp/bridge" | sort | tr '\n' ' ')"
case "$outcome" in
  'bridge_applied manual_blocked '|'bridge_blocked manual_applied ') ;;
  *) echo "Unexpected race result: $outcome"; exit 1 ;;
esac
psql -X -v ON_ERROR_STOP=1 -At -c "select public.ci_assert_manual_race()"
psql -X -v ON_ERROR_STOP=1 -f "$root/ci-approved-aim-concurrency.sql"
call_ingest fixture-team1-bridge-A-key 9 9 '2026-06-21 10:00:00+00' >"$tmp/approved-a" &
approved_a=$!
call_ingest fixture-team1-bridge-B-key 9 9 '2026-06-21 10:00:00+00' >"$tmp/approved-b" &
approved_b=$!
wait "$approved_a"
wait "$approved_b"
test "$(cat "$tmp/approved-a" "$tmp/approved-b" | grep -E '^(true|false)$' | sort | tr '\n' ' ')" = "false true "
psql -X -v ON_ERROR_STOP=1 -At -c "select public.ci_assert_approved_race()"
psql -X -v ON_ERROR_STOP=1 -f "$root/ci-reconciliation-rls.sql"
psql -X -v ON_ERROR_STOP=1 -f "$root/ci-baseline-function-parity.sql"
psql -X -v ON_ERROR_STOP=1 -f "$root/ci-mapping-guard.sql"
