# P2.9.5.3.4 – validation gate

Draft candidate based on P2.9.5.3.3, not for production rollout yet. Do not associate the Magione test session on the old Bridge.

## Local checks
- Run node tools/aim-session-bridge/tests/aim-parse-worker.test.mjs (synthetic parser; no vendor DLL).
- Run node --check on src.mjs and both changed lib modules.
- Build the webapp and package; verify release manifest includes the worker and upgrade from P2.9.5.3.3.

## Database gate
The SQL candidate in sql-review is deliberately outside migrations. Review it against the deployed RPC, generate the migration using the Supabase CLI and validate in a staging database. No live DDL was applied. Test two concurrent requests for the same canonical hash from separate Bridges in one team; one session and one hours application only. Check same hash in distinct teams, conflicting route, legacy raw-hash XRZ and all policy and authorization rejections. Do not automatically delete, merge or reassign historical sessions. Check historical component assignment before importing old sessions.

## Windows gate
Test with original XRZ in an empty watched folder; no XRK should be generated in that folder. Confirm canonical hash equals independently extracted XRK hash. Verify heartbeat during parsing, native/worker timeout and recovery (including process-tree termination), API timeout and retry. Repeat with XRK and both formats and check no extra hours. Verify update preserves configuration, key and state. If XRZ conversion does not produce an XRK, automatic import is blocked pending diagnosis.

## Existing observations
Magione: XRZ and XRK had different raw hashes, equal session start/driver/logger/profile, both needs_mapping. Live read-only inspection found no session in the target team at that start time (+/-2s). Do not assign arbitrary cars. Existing team-wide lookup by external_batch_id lacks a team-wide unique index; candidate adds team-scoped transaction serialization and flags possible legacy duplicates. It needs real concurrent database tests before release.
