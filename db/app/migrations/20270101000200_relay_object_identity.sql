-- migrate:up
SET LOCAL ROLE nano_relay;
SET LOCAL search_path = nano_relay;

-- Plain table `object` of nanoservice `relay`: an object's identity is its
-- group and its id, not its id alone (docs/01-deappje/02-relay.md,
-- "Push"). Ids are client-minted, and some are derived from a group id and
-- a user id, so with the id as the whole key a row in one group could hold
-- an id against every other group. The primary key becomes
-- `(group_id, id)`.
-- Rows that are here stay as they are: every id was unique on its own, so
-- every `(group_id, id)` is, and both columns are already NOT NULL. The one
-- statement swaps the constraint under a single lock, so no moment exists
-- in which the table has no key; the table is the relay's window (672
-- hours of rows at most), which is what the new index is built over.
ALTER TABLE object DROP CONSTRAINT object_pkey, ADD PRIMARY KEY (group_id, id);

-- dbmate records this version in the same transaction, and the role may
-- not write the ledger.
RESET ROLE;

-- migrate:down
SET LOCAL ROLE nano_relay;
SET LOCAL search_path = nano_relay;
-- Fails when two groups hold the same id by now: such rows are what the
-- change above allowed, and only a person can say which of them goes.
ALTER TABLE object DROP CONSTRAINT object_pkey, ADD PRIMARY KEY (id);
RESET ROLE;
