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

## Reconciliation gate (F3.3/F3.4)
Candidate SQL order for an isolated staging copy, after checking deployed definitions:
1. dedup candidate
2. historical hours candidate
3. attempt journal candidate (renames the dedup RPC and wraps its core)
4. hours preview candidate
5. manual ledger, manual reversal, manual accounting candidates
6. reconciliation intent, reconciliation apply, reconciliation ingest candidates (replaces the private journal core)
7. mapping guard candidate, after validating against the actual resolver.

The disposable CI runner now executes the full reconciliation workflow and two independent competing manual/Bridge connections. Code at d12e44053544fe2d479afdbad9e9d02ddeb4c200 passed all four Actions jobs, including initial approval/reversal/rollback. Code at b15f19d8f0b69dc186fe745c681044482b0fa53a passed SQL concurrency and both worker jobs; web/Vercel checks had not yet concluded at the time of this note. Do not equate fixture coverage with production readiness.

Before release:
- Confirm all checks on the final candidate SHA and exercise the approval UI with an owner, read-only user, single-permission user and another team. Check unavailable/expired/pending/applied states, error handling, mobile layout and actual IT/EN strings.
- Verify staging with production-equivalent constraints, functions, grants and triggers; do not copy credentials or real data into fixtures. Read-only schema checks confirmed the referenced bridge-key, bridge, permission, event-session and turn-metrics columns exist. Existing live turn triggers include default-driver assignment before conversion and hours sync after mutation; connected sessions also have hybrid overlap protection. These are not reproduced completely by the minimal CI fixture. A null original driver may be filled by the default-driver trigger; confirm intended behavior and preserve original receipt.
- Add a deterministic two-order concurrency test with controlled lock acquisition, concurrent approved retries, a manual edit while an approval is pending, and stale counter/maintenance changes. Exact reversal is conservative: later counter changes or missing original evidence must remain blocked.
- Check candidate private RPC grants, approval expiry and renewal, stale attempts, cross-team isolation and single-consumption receipts under actual JWT/RLS. Existing live internal hour/reconcile RPCs were checked: anon/authenticated do not have direct EXECUTE grants.
- Verify event/session/turn linkage including existing event_sessions, preservation of metric fields, and reconciliation after manual edits. Ensure unauthorized origin/link changes cannot bypass accounting.
- Establish staging deployment and migration/rollback plan, then complete integrated Windows heartbeat, upgrade, retry and real XRZ/XRK import tests. Never run this candidate SQL directly against production. The old Magione files remain untouched; no demonstration records should be deleted until explicitly planned and backed up.

## Baseline preflight and staging boundary
- Execute `staging-baseline-preflight.sql` in read-only mode on the intended **baseline**. On the existing production baseline, all 43 object checks returned `ok` on 2026-12-07 (23 column groups, 9 RPC signatures/access checks, 3 trigger presence checks, 3 unique indexes and 5 absent candidate tables). No DDL or data changes were performed. Presence checks do not verify full function semantics, every column constraint or staging parity.
- SQL CI at `7ffb578ff5b323a916d4df68e535bf7a8a9b254d` passed the ordinary automatic-turn regression, stale-review reauthorization guard, concurrent approved retries and role-level reconciliation RLS tests. The role tests still simulate actor claims; actual Supabase Auth remains a staging gate.
- Do not apply candidate DDL to production. Obtain an isolated staging database with the baseline schema, current triggers, grants and actual Auth test accounts; use synthetic test data only. Capture original function definitions and ACLs before installing. Apply candidates in the previously documented order in a single transaction after successful preflight, then run all staging smoke/functional tests. Keep the staging application deployment separate and prevent the production Bridge from targeting it accidentally.
- For a failed pre-commit installation, rollback the transaction. For a failed post-install test, stop writers first and retain audit evidence; restore the isolated staging baseline rather than deleting audit records piecemeal. A production rollout/rollback procedure must be reviewed separately, accounting for writes committed after deployment.

## Windows candidate artifact and upgrade gate
- The full candidate at da78bab6aa3e37b9658da92ed6cdbc4e9ce58646 passed all four GitHub Actions jobs and Vercel. This is a verified baseline, not a production release.
- The worker workflow now exports the ZIP, SHA-256 text file and release metadata, tests the updater on a synthetic P2.9.5.3.3 installation under a temporary LOCALAPPDATA, and uploads a candidate-only artifact after the Windows job succeeds. The embedded manifest validates the files selected for upgrade, and the updater checks installed hashes, refuses failed stops and keeps a uniquely named previous-code backup. The manifest is not a digital signature; compare the archive SHA-256 with the trusted CI run before using it.
- Do NOT use UPDATE_WINDOWS.bat on a production-connected Bridge yet. The candidate artifact is for isolated testing; the WebApp/database changes must first be validated together on staging. The existing offline test is read-only and can be run with the old Bridge stopped. No real key, configuration, AiM DLL, or customer data is bundled.
- Windows CI uses a synthetic installation and stub stop script, not a real running Bridge or official AiM DLL. Verify real stop/process-tree cleanup, native parsing/heartbeat, duplicate XRZ/XRK handling, protected data preservation and rollback on Windows against the staging backend. A successful synthetic upgrade does not close this physical test gate.

## Physical offline watcher acceptance — 2026-12-10
- Candidate c0df630aaf989149b6f1242586a75d6179f3a382: all four GitHub Actions jobs (run 48527085712) and Vercel succeeded. Windows artifact 16397251457. The inherited process-scoped PowerShell policy regression is covered by an actual PowerShell child test; credentials remain isolated.
- Operator-supplied JSON report (schema mm_aim_offline_watcher_v1) for the corrected candidate was independently reviewed: pass=true, all 13 assertions true, 9 heartbeat calls (8 while processing), 3 resolve and 3 ingest calls to the loopback simulation, 1 simulated hours application. Report duration 341.673 seconds. Report SHA-256: 34cf3a97d6c6e88ce6eb4ee5c3fbf985af8a1b7566aa9f1a954f8bf0f32a7571. Raw report not committed.
- Real installed AiM DLL processed the equivalent Magione XRZ/XRK pair. Identical canonical hashes, 18 timed laps, best lap 74.659 seconds, track 1657.722 seconds, engine 1651.617 seconds; original file hashes and directory contents unchanged. Conflict state persisted, retry delay respected, explicit restart retry accepted and second format recognized as a simulated duplicate.
- CLOSE only the real-file offline watcher acceptance gate. The loopback server deliberately simulates backend decisions and hours. This is not a real backend import, not an installed production upgrade, and not a staging Auth/RLS validation. Keep production unchanged.
- Remaining release gates: isolated production-equivalent staging, actual JWT/RLS and operator UI, real backend import and reconciliation including mapping guard, installed upgrade/rollback and real Windows process-tree cleanup. Do not require repeating the successful offline test unless relevant Bridge code changes. Avoid unnecessary feature changes while these gates remain open.

## Physical Windows offline acceptance — PASS (2026-12-10)
- Tested candidate `c0df630aaf989149b6f1242586a75d6179f3a382`, artifact 16397251457, GitHub Actions run 48527085712: four jobs successful, Vercel success. The earlier physical attempt failed because the isolated parser environment dropped the inherited PowerShell process policy; the corrected worker preserves it without relaxing system/user policy or passing Bridge credentials. Windows CI validates real PowerShell child invocation.
- User-supplied offline watcher report: schema mm_aim_offline_watcher_v1, version p2.9.5.3.4, mode loopback_simulation_no_production, 13/13 checks true, pass=true, duration 341.673 s. Report confirms 9 heartbeat calls (8 while processing), 3 routing calls and 3 ingest calls to the loopback simulation. One simulated hours application; equivalent XRZ/XRK recognized, review persisted, explicit retry after restart accepted, duplicate acknowledged, baseline and source files/directories unchanged.
- All three payload summaries agree on session identity, lap sequence and engine/track duration. 18 timed laps, best 74.659 s (lap 17), track 1657.722 s, engine 1651.617 s (0.4587825 h). Raw report and identifying source details are not committed.
- Close the physical **offline parser/watcher** gate only. Still open: real backend staging using actual Auth/JWT and representative schema, mapping guard, UI permissions/functional tests, real upgrade and rollback on Windows against staging, and actual server-side accounting/deduplication end to end. Do not start the production-connected candidate, install candidate SQL in production, or treat the mock server's one hours application as proof of live accounting.

## Atomic database installation rehearsal — PASS (2026-12-10)
- Revision fe3484cedcfccc17ebb3dcd981cc0fe8fcfef41c, Actions run 48530670260: all four jobs and Vercel success. Selected real baseline functions and synthetic database only, no production DDL.
- Fresh isolated database passed all 43 baseline preflight checks. All eleven candidate files ran inside one transaction; forced error at the end rolled back all DDL/ACLs, confirmed by schema dump comparison. A second installation committed successfully and completed the manual-to-AiM reconciliation smoke test with exactly one official hours application.
- Mapping candidate passed state, inactive bridge, foreign targets, read-only actor and mandatory resolver retry checks.
- UI candidate now resets local state across tenant/turn changes, blocks retry after uncertain authorization until fresh server read, and localizes the import attempt history. The new React interaction test uses actual components with synthetic DOM and mocked Supabase responses. Its results must be checked on the current candidate; this does not establish real browser layout, Auth or PostgREST parity.
- Remaining release prerequisites: isolated Supabase-compatible staging with actual Auth test accounts and API permissions; UI check in a real browser; real staging import and Windows update/rollback. The shared online database also contains BRC Production objects. Never copy or mutate those objects or production data as part of this Motorsport staging rehearsal. Do not incur new hosted-service charges without approval.
