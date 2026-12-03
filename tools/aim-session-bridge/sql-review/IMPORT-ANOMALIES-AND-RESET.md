# P2.9.5.3.4 – Import anomaly and pre-production gates

The existing online dataset is synthetic and will be reset before onboarding real teams. Use inconsistent sample records as negative test cases, not as evidence for production aliases. Do not repair fictional chassis numbers or create real associations based on similarity.

## E – Outcome handling (candidate)
- Existing resolver statuses remain authoritative: resolved, needs_mapping, conflict, blocked. The resolver already records authenticated observations in connected_routing_observations; do not introduce a parallel routing queue.
- Official ingest success requires HTTP success AND explicit duplicate boolean, session_id and batch_id. A lost or malformed success response is retryable using the same canonical batch identity.
- HTTP 409 with historical_hours_review, duplicate_conflict, routing_review stays in review locally; no upload acknowledgement. Retry no sooner than five minutes for these ingest conflicts.
- Authorization and transient network/server failures retain the original file and retry with backoff; unknown 4xx remain retryable rather than being silently lost.
- Canonical identity failures are blocked for technical review. A repaired client/file requires an explicit retry path.
- These local state categories are not yet a persistent, end-to-end web review queue.

## F – Integrate the existing import/association UI
Inspect actual routes and existing team role checks before extending the interface.
- Show a single logical session per team and verified canonical hash, with source-file aliases and attempts retained separately. Never join across team IDs. Unknown canonical identity must not be automatically grouped by filename.
- Persist structured ingest anomalies after verified bridge authentication, separately from any rolled-back official import transaction; do not trust a client-supplied team_id or suggested car.
- Show original and resolved profile/logger/car, time validity, the reason and permitted next action. Use existing observation history and mapping workflows wherever possible.
- For mapping, explicitly choose vehicle and date range; reject overlapping or incompatible logger assignments; rerun server resolver on approval. Do not infer identity solely from similar name or mismatched chassis.
- For historical hours, preview exact mount IDs, component IDs, engine hours, maintenance/reset semantics and pre-existing manual turns. A partial-session mount, incomplete history or post-session service requires review. Never override a security or policy rejection from the UI.
- For manual turn reconciliation, compare event/car/time and existing hours, show proposed delta, and require explicit confirmation before applying adjustment. Use ledger target snapshots for future reversals, not current assignments. Legacy rows lacking snapshots require review.
- Keep role-gated, auditable transitions with reviewer, timestamp, reason and before/after state. No direct browser invocation of privileged hours RPCs.

## G – Acceptance and release
Test real resolver, RLS, team switching and unauthorized roles; equal hashes across distinct teams; conflicting routes; older clients; malformed response/lost response; disconnected and resumed Bridge; duplicate retry after restart; historical mounts and revision reset; existing manual turn; reversal; ignored item and explicit retry; Windows upgrade/rollback and heartbeat. The offline Magione report passed 13/13 checks but did not exercise server writes.

## Pre-production reset (not authorized to execute yet)
1. Inventory all test data, users, memberships, storage objects, keys and configuration. Separate required system seeds and migrations from tenant test rows.
2. Take verified backups and document restore procedure. Rehearse cleanup on an isolated copy. Determine foreign-key order, cascades and triggers; do not use blanket TRUNCATE CASCADE.
3. Stop Bridges; archive or move test files outside watched folders; revoke test credentials before clearing local state. Preserve the installer/runtime where appropriate.
4. Execute reviewed tenant-scoped cleanup only after explicit approval and verify zero residual sessions, hours ledgers, manual turns and test associations. Verify security and configuration remain intact. Rotate/reissue keys as needed.
5. Onboard real team and verify first-run baseline; explicitly choose historical import mode rather than allowing historical files to upload silently.
