# `group`

Owns groups, memberships and invites, and two processing-object types: `group_purge`, the
deletion of a group, which drives three other nanoservices until nothing of the group remains,
and `user_purge`, the deletion of an account. Directive §2 for every table, §3 and §5 for the
types, §6 for the Kratos call, §7 for every message.

## Tables

### `groups`

Named in the plural because `GROUP` is a reserved word in PostgreSQL and the scaffold renders
identifiers unquoted (round 22). The nanoservice keeps its name.

| column | type | notes |
|---|---|---|
| id | uuid | primary key, server-minted |
| parent_group_id | uuid, nullable | the parent for a subgroup |
| created_by | uuid | Kratos identity id |
| created_at | timestamp | |
| deleted_at | timestamp, nullable | stamped by `DeleteGroupRequest`; the row goes when the purge finishes |

Invariants: `parent_group_id` never forms a cycle (depth is checked on create; one level is
enough for now, but the column allows deeper). No name, no avatar: those are an encrypted object
of type `group_profile` in the object log, so the server stays blind.

Queries: by id; by `parent_group_id` (subgroups of a group); all groups a user is in (join on
membership).

### `membership`

| column | type | notes |
|---|---|---|
| id | uuid | primary key |
| group_id | uuid | |
| user_id | uuid | Kratos identity id |
| role | string | `admin`, `member` or `viewer` |
| joined_at | timestamp | |

Unique `(group_id, user_id)`. Index `(user_id)`.

Invariants: the creator is inserted as `admin` in the same transaction as the group; a subgroup
membership requires a parent membership (checked under the parent's membership row, on accept
and on `AddMemberRequest`); removing a
user from a group removes them from every subgroup in the same transaction; the last admin cannot
leave while other members remain.

Roles. `admin` manages members, invites and roles and can delete the group. `member` reads and
writes. `viewer` reads: holds the group keys like anyone else, but `relay` refuses its pushes
to the log and `device` refuses it as the approver of another user's device. It does not answer
history requests either (2027-01-01; it did, as "serving what it holds, not writing"): what a
holder pushes back lands in the log as the group's rows and nothing in a value says who wrote
it, so serving history is writing (`02-relay.md`, "History requests"). An invite carries
the role its joiners get (`member` or `viewer`); `SetMemberRoleRequest` (admin) changes it later.
The server enforces exactly those refusals; the clients hide the controls.

### `invite`

| column | type | notes |
|---|---|---|
| id | uuid | primary key |
| group_id | uuid | |
| code | string | unique, 10 characters from a 32-symbol alphabet, server-minted. The shared link is `/join/<code>#<secret>`: the fragment is 16 random bytes minted on the creating device, kept in that device's local store, never sent to the server; it authenticates the joiner's key request (`02-device.md`). |
| role | string | the role a joiner gets: `member` or `viewer` |
| created_by | uuid | |
| expires_at | timestamp | |
| max_uses | int32 | 0 = unbounded |
| uses | int32 | |
| revoked | bool | set by the removal of a member, for every invite of the groups the removal takes a membership from; never cleared |

Accepting locks the invite row, checks expiry, revocation and `uses < max_uses`, inserts the
membership, increments `uses`, commits. A subgroup invite also checks parent membership.

**A removal revokes** (2027-01-01). `RemoveMemberRequest` sets `revoked` on every invite of the
group and of its subgroups that is not revoked yet, in the transaction that deletes the
memberships. An invite is a link people keep: the person removed knows the one they came in
through and any they made, it may have uses and weeks left, and nothing else remembers that
they were removed, so without this the removal lasted until they opened the link again. An
accept takes the group's lock before the invite's, as the removal does, so it sees the
membership and the invites as they were before the removal or as they are after it, never the
one without the other. The invites go for everyone, not only for the person removed: the
server cannot tell who holds a link, and an admin hands a new one to whoever should still
join. Leaving is not a removal and revokes nothing. No API lists a group's invites or revokes
one by hand yet; that is the next step, and until then removal is the one thing that revokes.

## Processing object `group_purge` (prefix `gpr`)

Created by `DeleteGroupRequest` (caller must be admin): in one transaction the handler stamps
`group.deleted_at`, deletes the group's memberships and invites, and `TypedStore::create`s one
purge object for the group and one per subgroup (recursively). From that commit on,
`CheckMembershipRequest` answers "not a member" for everyone, so no client can read or write
the group; a client that was offline learns of the deletion from that answer and purges locally.

Spec: `group_id` (immutable), `parent_purge_id` (nullable, immutable: set on a subgroup's purge).
Status: `phase` (`purging`, `done`), `objects_remaining`, `blobs_remaining`, `keys_remaining`
(int64, nullable), `subgroups_remaining` (int32).

Reconcile pass (level-triggered, one `Outcome`):

1. `meta.deleting()` ⇒ `Delete` (a purge object is only ever deleted by its own pass; nothing
   external to confirm).
2. Count purge objects whose `parent_purge_id` is this one (own table, repository query). If
   any ⇒ status `subgroups_remaining = n`, `Converged.after(30s)`.
3. Send `PurgeGroupObjectsRequest`, `PurgeGroupBlobsRequest`, `PurgeGroupKeysRequest` (between
   fences, invariant 7), each returning `PurgeResult { remaining }`. A failed send ⇒ `Retry`.
4. All three zero ⇒ delete the `group` row (repository, own table), status `phase = done`,
   `Delete`. Otherwise record the counts and `Converged.after(1m)`: `storage` deletes the group's
   bucket prefix a batch per call, so a group with many photos takes a few passes.

Worker policy: `resync` 1h, `backoff` 10s to 5m, `max_attempts` 0 (unbounded: a purge must
finish and is surfaced by age if it does not), `attempt_timeout` 60s.

Every purge request is idempotent on the receiver (delete where `group_id = $1`, report what is
left), so a repeated pass after a lost response is harmless.

## Processing object `user_purge` (prefix `upr`)

Created by `DeleteAccountRequest` (the caller deletes only themself). The handler creates the
object and returns; from then on the api crate refuses every other call from that identity
(`CheckMembershipRequest` still answers truthfully until the memberships are gone, so in-flight
sync finishes cleanly). Spec: `user_id` (immutable). Status: `phase` (`leaving`, `devices`,
`identity`, `done`), `groups_remaining`, `devices_remaining`, `identity_deleted`.

Reconcile pass:

1. `meta.deleting()` ⇒ `Delete`.
2. Memberships of the user remain ⇒ take one (deepest subgroup first, so a parent leave never
   has to cascade). If the user is the only member: stamp `deleted_at` and create a `group_purge`
   for that group (and its subgroups). Otherwise, if they are the only admin: promote the
   `member` with the earliest `joined_at`, or the earliest `viewer` if there is no member. Delete the membership, commit, send `MemberRemoved`. Status
   `groups_remaining`, `Converged.after(0)` (one group per pass keeps each transaction small).
3. Send `PurgeUserDevicesRequest { user_id }` → `PurgeResult { remaining }`; non-zero ⇒ record and
   `Converged.after(30s)`.
4. `identity_deleted` false ⇒ `kratos.delete_identity(user_id)` through `Call::dispatch`, fenced
   on the claim; `Retry` (confirm on the next pass by reading the identity: absent ⇒
   `identity_deleted = true`).
5. `Delete`.

Worker policy as `group_purge`. Objects the user authored stay: they belong to their groups and
are ciphertext, and the author inside them becomes an id without a profile, which clients
already tolerate.

## Messages

| Handles | Response | Behaviour |
|---|---|---|
| CreateGroupRequest | Group | insert group + admin membership; for a subgroup, caller must be a parent member |
| DeleteGroupRequest | Group | see `group_purge` above |
| DeleteAccountRequest | AccountDeletion | see `user_purge` above |
| GetGroupRequest | Group | caller must be a member |
| ListGroupsRequest | GroupList | all groups of the caller, with parent ids |
| CreateInviteRequest | Invite | caller must be admin |
| AcceptInviteRequest | InviteAccepted (the membership and the invite: its id goes on the joining device's key request) | see invite invariants |
| AddMemberRequest | Membership | subgroups only: caller is `admin` or `member` of the subgroup, the user a member of the parent; insert the membership with the given role (`member` or `viewer`); no invite, no acceptance; refused on a top-level group. The caller's device then wraps the subgroup keys for that user's devices (`02-device.md`, subgroup trust) |
| ListMembersRequest | MemberList | user ids and roles; caller must be a member |
| RemoveMemberRequest | Membership | caller admin; cascades to subgroups; revokes the invites of the groups it takes a membership from, in the same transaction; sends `MemberRemoved` after commit |
| SetMemberRoleRequest | Membership | caller admin; `admin`, `member` or `viewer`; the last admin cannot be demoted while other members remain |
| LeaveGroupRequest | Membership | cascades to subgroups; sends `MemberRemoved` after commit |
| CheckMembershipRequest | MembershipCheck | `(user, group)` → member yes/no and role |

| Sends | Response | To |
|---|---|---|
| MemberRemoved | (void) | device |
| PurgeGroupObjectsRequest | PurgeResult | relay |
| PurgeGroupBlobsRequest | PurgeResult | storage |
| PurgeGroupKeysRequest | PurgeResult | device |
| PurgeUserDevicesRequest | PurgeResult | device |

`MemberRemoved` carries `(group_id, user_id, removed_at)`. It is an event (Directive §7: "an event
is not a cascade"): `device` acting on it is desirable, not required for `group`'s own
correctness. A messenger send is remote I/O, so it happens after the transaction commits
(invariant 7).

## External calls

| System | Call | Strategy | Irreversible | Argument |
|---|---|---|---|---|
| kratos | delete_identity | idempotent | yes, but the user asked for exactly this | Kratos admin `DELETE /admin/identities/{id}`; a 404 on repeat is success. Dispatched from the `user_purge` pass under its claim. |

The admin API is reached over the in-cluster service address; no secret.

## API

`GroupService`: CreateGroup, GetGroup, ListGroups, CreateInvite, AcceptInvite, AddMember, ListMembers,
RemoveMember, SetMemberRole, LeaveGroup, DeleteGroup, DeleteAccount. Every method requires a Kratos session; the api crate
passes the identity id as the caller.

## Implementation record

What the code settled beyond the text above (`nanoservices/group`, 2026-10-30):

- **The order of a deletion is stamp, object, rows.** `DeleteGroupRequest` stamps `deleted_at`
  on the group and its subgroups under the group's lock and commits; creates the purge objects
  (ids `UUIDv5(group_id, "group_purge")`, so a retry adopts); then deletes the memberships and
  invites. A group stamped `deleted_at` answers no membership from the first commit on, whatever
  rows remain, and the purge's first pass deletes any rows the handler did not get to. A retry
  after a crash between stamp and object is authorised by the admin's row, still there; after
  the rows went, the group is gone to everyone. `TypedStore::create` runs its own transaction,
  so the handler cannot put the object and the rows in one, and this order is the one in which
  no crash deletes what nobody asked for (`src/purge.rs`).
- **A purge object removes itself in two passes.** `Delete` is accepted on a deleting object
  only (invariant 6), so the pass that finds every receiver empty deletes the group row and
  `mark_deleted`s its own object; the next pass, due at once, re-drives the same checks and
  returns `Delete`. `user_purge` ends the same way.
- **The identity deletion is confirmed by a read.** `identity_exists` (a lookup beside the
  adapter, not an adapter) runs before the dispatch and again on the next pass; the status's
  `identity_deleted` is set from the lookup, never from the ack. The admin API is
  `KRATOS_ADMIN_URL` (`http://kratos-admin:4434`), set in `k8s/app/deployment.yaml`.
- **Every membership change locks the group row first.** The last-admin rule and the one-row-per-
  user rule are counts and inserts under that lock; the unique index on `(group_id, user_id)` is
  the backstop. Locks are taken group first, then invite: an accept reads the invite's group
  without a lock before locking either.
- **Rules the text left open.** The last member cannot leave (`FailedPrecondition`: delete the
  group instead), so no group is ever empty and unreachable. Removing oneself is refused in
  favour of leaving. An invite or `AddMember` hands out `member` or `viewer` only. A subgroup
  cannot have subgroups for now (the column allows it; the cascades are recursive). A member
  accepting again is a no-op that consumes no use. An account being deleted is refused on
  every `group` call but `CheckMembershipRequest` (the api crate has no table to read, and the
  handler is the authority); `device`, `relay` and `storage` keep answering such a user until
  its memberships are gone, as designed.
- **Messages.** `MembershipCheck { role: Option<Role> }` (`is_member()` is `role.is_some()`);
  `MemberRemoved { group_id, user_id, removed_at }`; the purge requests carry the one id and
  `PurgeResult { remaining }`. `Role` is an enum in `crates/messages` with its lowercase names
  on the wire and in the tables. On the API, ids are UUID text, times are milliseconds since
  the epoch (0 unset), roles their names.

What the security review of 2027-01-01 changed:

- **Removing a member revokes the invites** of the group and its subgroups
  (`repository::revoke_invites_in_tree`, in `handle_remove_member_request`'s transaction; "A
  removal revokes" above). `revoked` was a column nothing ever set. `RevokeInvite` and a listing
  of a group's invites are not built: no RPC was added in that round.

## Tests

- Unit: invite acceptance under expiry, revocation and max uses; subgroup accept without parent
  membership is refused, and so is `AddMember` of a non-member of the parent or on a top-level
  group; last-admin rule, also against demotion; an invite's role lands on the
  membership; the purge pass as a function of
  `(subgroups_remaining, three counts)` → `Outcome`.
- Integration (testkit, database per test): remove from parent cascades to subgroups in one
  transaction; a removed member is refused on the link they joined through, as is everyone
  else, in the group and its subgroups, while another group's link and a new link from an admin
  still admit, and a member who left comes back on a link that is still good; two concurrent accepts of a single-use invite admit exactly one; `MemberRemoved`
  is sent exactly once per removal; deleting a parent with a subgroup purges the subgroup first
  and the parent's pass waits; a lost `PurgeResult` is retried and the receiver's purge is
  idempotent; an account purge for a user who is sole admin of one group, sole member of
  another and plain member of a third ends with a promoted admin, a group purge, a rotation
  push, no device rows and one `delete_identity` call.
- `effecttest`: `kratos.delete_identity` with ack loss and a 404 on repeat.
