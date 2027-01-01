# relay

The relay — ciphertext per group until every holder has acked it, 672 hours at most, tombstones included; the counter; per-device acked cursor; history requests.

Rendered by the scaffold from `docs/01-deappje/manifest.yaml`.
The Directive sections that bind this nanoservice: §2 (table ownership), §7
(cross-nanoservice rules for every message it sends), §10 (this file and
`flows.md` must stay true).

## What it owns

Plain tables (schema `nano_relay`): `object`, `group_head`, `group_device`, `history_request`.

## Files

| File | Responsibility |
|---|---|
| `src/lib.rs` | The `Relay` struct, its constructor (pools, providers, calls), the schema marker, and its `basable_app::Component` impl: `loops()` lists every worker and ticker it runs (none for a plain executor). |
| `src/handlers.rs` | `impl RelayHandler<R>`: one `handle_<snake_message>` per handled message. The rules are pure functions with unit tests: `cas` (compare-and-set on seq), `is_holder`, `ack_allowed`, `announces_head` (a `quiet` push sends no `GroupHeadAdvanced`), the batch validations; the constants `MAX_VALUE_BYTES`, `DEFAULT_PAGE`, `MAX_PAGE`, `CLAIM_TAKEOVER`, `WINDOW`. Every write runs under `repository::lock_head`. A device id is its user's: `callers_device` (before the transaction; asks `device` only for a device without a row or a row without an owner) and `callers_row` (the row again, under the lock), over the pure `row_owner`. |
| `src/repository.rs` / `src/model.rs` | Typed sqlx queries over this nanoservice's pool, each taking its executor; `lock_head` is the counter row under `FOR UPDATE`, created with zeros on first sight. The row structs. |
| `src/worker.rs` | The two hourly sweeps: `evict_by_ack` and `evict_by_age` (each group's floor moved under its counter lock, stale devices dropped), `tick_expire_history_requests`. |
| `src/worker.rs` | The ticker workers (`evict_objects` every 1h, `expire_history_requests` every 1h), listed in this nanoservice's `loops()` (`src/lib.rs`), started by the app and joined on shutdown. |
| `tests/integration.rs` | Integration tests on the testkit (a database per test). |
| `flows.md` | State machines, sequences, edge cases. |

## Messages

Handles: `PushObjectsRequest` → `PushResult`, `PullChangesRequest` → `ChangeSet`, `AckSeqRequest` → `AckResult`, `GetHeadsRequest` → `HeadList`, `RequestHistoryRequest` → `HistoryRequest`, `GetHistoryRequestRequest` → `HistoryRequest`, `ListHistoryRequestsRequest` → `HistoryRequestList`, `ClaimHistoryRequest` → `HistoryRequest`, `PushHistoryRequest` → `PushHistoryResult`, `DeviceLeftGroup`, `PurgeGroupObjectsRequest` → `PurgeResult`.
Sends: `CheckMembershipRequest`, `CheckDeviceOwnerRequest`, `GroupHeadAdvanced`, `ObjectDeleted`, `HistoryRequested`, `HistoryReady`.

API: `RelayService` in `api/src/services/relay.rs` (PushObjects, PullChanges, AckSeq, GetHeads, RequestHistory, GetHistoryRequest, ListHistoryRequests, ClaimHistory, PushHistory).
