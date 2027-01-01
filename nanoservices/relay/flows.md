# relay flows

A plain executor with two hourly sweeps. Member devices are the store; the
server keeps, per group, the rows some device has not acked yet, 672 hours
at most (`WINDOW`), tombstones included, and forgets everything after.
Every write to a group's log and every move of its floor runs under the
group's counter row locked `FOR UPDATE` (`repository::lock_head`): a seq
is handed out and committed in one transaction, so no reader ever sees a
higher seq commit before a lower one.

## A push (`PushObjects`)

```mermaid
sequenceDiagram
    participant D as device
    participant R as relay
    participant G as group
    participant V as device (nanoservice)
    participant S as storage
    D->>R: PushObjects (group, objects with base_seq, quiet)
    R->>G: CheckMembership: admin or member
    R->>R: the device's row carries the caller (else: not your device)
    R->>R: lock group_head; holder? (ack >= floor) else behind_floor
    R->>R: per object: no row or base == seq: write at head+1; else conflict with the current row
    R->>R: commit
    R-->>V: GroupHeadAdvanced (head, writer device), unless quiet
    R-->>S: ObjectDeleted per tombstone
    R-->>D: accepted (id, seq), conflicts (id, current), head
```

A `quiet` push (`handlers::announces_head`) is written like any other and
wakes nobody: no `GroupHeadAdvanced`, so `device` sends no silent push, and
the next pull of every device finds its rows. It is what a phone that
shares its position sends once a minute (`docs/01-deappje/08-map.md`, L6);
the server cannot tell what a quiet push holds, and its tombstones still
reach `storage`, which cannot know the object has no files.

The compare-and-set (`handlers::cas`), over the group's own row under the
id (`repository::get_object`): no row, or `base_seq` equal to the row's
seq, accepts and takes the next seq; anything else answers the
current row, tombstone or not. The holder check (`handlers::is_holder`)
refuses the whole batch when the device has no row or its ack is below the
eviction floor: a device that has not seen everything the server evicted
cannot be trusted with an empty slot, `base_seq = 0` included.

## Whose a device is

Every call that writes as a device (`AckSeq`, `PushObjects`,
`RequestHistory`, `ClaimHistory`, `PushHistory`) is the caller's own
device or `PermissionDenied` (`not your device`). The `group_device` row
carries the user who registered the device (`user_id`), so a device that
has acked is checked against the row the handler reads anyway
(`handlers::row_owner`). `device` is asked, through
`CheckDeviceOwnerRequest`, only where the row cannot answer:

```mermaid
stateDiagram-v2
    [*] --> no_row: the device never acked in this group
    no_row --> bound: AckSeq 0, after device answered "the caller's"
    no_row --> no_row: any call by another user, or for an unregistered id (refused, nothing made)
    unbound --> bound: the owner's next call, after device answered "the caller's"
    unbound --> unbound: any other caller (refused, nothing bound)
    bound --> bound: AckSeq 0 again (device asked again: a removed device does not start over)
    bound --> [*]: DeviceLeftGroup, the age rule, the purge
```

`unbound` is a row from before the owner column (2027-01-01). The check
before the transaction is `callers_device`; the row read under the counter
lock must still be the caller's (`callers_row`).

## Pull, ack, heads

- `PullChanges` pages rows with `seq > since_seq`, oldest first, with the
  head, the floor, the lowest ack among the group's devices and `more`.
- `AckSeq` (`handlers::ack_allowed`): a device's first act in a group is 0,
  which creates its row, for the caller's own device; acks are monotone, never above the head; 0 again
  starts over. The row's ack pins the group's minimum, so nothing it has
  not acked is evicted by ack from under it.
- `GetHeads` answers the groups the caller is a member of among those
  asked; one left out is one the caller is no longer in.

## History (`RequestHistory`, `GetHistoryRequest`, `ListHistoryRequests`, `ClaimHistory`, `PushHistory`)

```mermaid
stateDiagram-v2
    [*] --> unfillable: no other device at or above the floor (nothing stored)
    [*] --> complete: the restore witness covers the range (nil id, nothing stored)
    [*] --> open: a row, HistoryRequested to the holders (none when an older open request covers it)
    open --> claimed: ClaimHistory by a holder whose role writes (first wins; the rest: taken; the claimer again: claimed)
    claimed --> open: 5 minutes without complete (abandoned: claimable again)
    claimed --> claimed: PushHistory, oldest first, rows re-inserted at their original seqs, through_seq recorded; HistoryReady to the requester
    claimed --> complete: PushHistory complete (completed_at, through_seq = to_seq; the row stays)
    open --> complete: the covering request's complete push
    complete --> [*]: 672 hours after completed_at (expire_history_requests)
    open --> [*]: 672 hours after created_at
    claimed --> [*]: 672 hours after created_at
```

`GetHistoryRequest` answers any member with the row and its status for the
caller (`open`, `claimed`, `taken`, `complete`): the requester reads it on
every sync, so a lost `HistoryReady` costs only the wait for that sync, and
`not_found` means swept (the requester starts over). Every answer names
`claimed_by` to the claimer only.

Serving history is writing (`handlers::serves_history`): the entries land
in the log as the group's rows, and nothing in a value says who wrote it
or that it was ever there. A viewer's claim is refused, and the role is
asked again at every push, so a claimer made a viewer since pushes nothing
more and its claim is taken over after five minutes.

A re-inserted row keeps its seq and gets a fresh `uploaded_at`; an id the
group already has a row for, at any seq, live or tombstone, is skipped: the
current row always wins. Neither the head nor the floor moves.

## Sweeps

- `evict_objects`, by ack: per group, rows at or below the lowest ack go
  and the floor follows it. By age: rows uploaded before `now - 672h` go,
  batched, each group's floor follows the highest seq taken, and the
  group's devices below the new floor that have not acked within the
  window lose their row (they start over when they are back). A device
  catching up (a recent ack below the floor) keeps its row.
- `expire_history_requests`: an open request goes a window after it was
  made, a complete one a window after it completed.

## Edge cases

| # | Trigger | Code path | Behaviour |
|---|---|---|---|
| 1 | A push from a device with no row, or below the floor | `handle_push_objects_request` | `BehindFloor { evicted_through_seq }`, whatever the batch holds; the device starts over (ack 0, pull, history) |
| 2 | A viewer pushes | same | `PermissionDenied`; a viewer pulls and acks |
| 3 | A value over 1 MiB, an empty value, a live object without one, an id twice | same | `InvalidArgument` for the whole batch |
| 4 | An id another group holds a row for | same | Nothing: an object is `(group_id, id)`, so the other group's row is another object and is never read |
| 5 | A delete over a stale base | same | A conflict carrying the current row, like any edit |
| 6 | A live push from the tombstone's seq | same | Accepted: an un-delete is the client's decision |
| 7 | Two replicas push to one group at once | `lock_head` | Serialized on the counter row: a gap-free sequence |
| 8 | A first ack above 0, a backwards ack, an ack above the head | `handle_ack_seq_request` | `FailedPrecondition` |
| 9 | A history request in a group with no other holder | `handle_request_history_request` | `unfillable`, nil id, nothing stored, nobody woken |
| 10 | The requester claims its own request | `handle_claim_history_request` | `InvalidArgument` |
| 11 | A claim by a device below the floor | same | `PermissionDenied` |
| 12 | A claimer that stops | `claimable_requests`, `claim_request` | Listed and claimable again after five minutes; the first claimer's later push is refused |
| 13 | A history push out of order, outside the range, for another object, above the head | `handle_push_history_request` | `InvalidArgument`; nothing landed |
| 14 | A history push for a request that was completed or expired | same | `NotFound` |
| 15 | Eviction by age while a device is catching up | `evict_by_age` | The device's row stays while its ack is recent; it loses it after a window without acks |
| 16 | A purge of a group with many rows | `handle_purge_group_objects_request` | Ten thousand rows per call, the counter and the devices with the last batch; `remaining` says what is left |
| 17 | A call that names another member's device, or a device nobody registered | `callers_device`, `callers_row` | `PermissionDenied` (`not your device`) at the ack, the push, the history request, the claim and the history push; no row is made or moved |
| 18 | A row from before the owner column | `callers_device` | `device` is asked once; the row is bound to its owner and answers by itself from then on; anyone else is refused and binds nothing |
| 19 | An ack of 0 by a device that was removed | `handle_ack_seq_request` | `PermissionDenied`: 0 always asks `device`, so a removed device gets no row back |
| 20 | A viewer claims a history request, or pushes under a claim it took as a member | `handle_claim_history_request`, `handle_push_history_request` | `PermissionDenied`; nothing lands, the request stays open (or is taken over after five minutes) for a holder whose role writes |
