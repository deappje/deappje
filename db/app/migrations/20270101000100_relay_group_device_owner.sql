-- migrate:up
SET LOCAL ROLE nano_relay;
SET LOCAL search_path = nano_relay;

-- Plain table `group_device` of nanoservice `relay` gains `user_id`: the
-- user who registered the device, as `device` answered it when the row was
-- made (docs/01-deappje/02-relay.md, "Pull and ack"). Every call that names
-- a device is refused when the row belongs to another user, so a member
-- acks, pushes, requests and answers history only as a device of their own.
-- The database holds rows from before this column: it is nullable and
-- nothing is backfilled here, because who registered a device is `device`'s
-- to answer (the Directive §2) and no migration reads across schemas. A row
-- without an owner takes one on its device's next call, after `relay` asked
-- `device` (CheckDeviceOwnerRequest); until then it acts for nobody.
ALTER TABLE group_device ADD COLUMN user_id UUID;

-- dbmate records this version in the same transaction, and the role may
-- not write the ledger.
RESET ROLE;

-- migrate:down
SET LOCAL ROLE nano_relay;
SET LOCAL search_path = nano_relay;
ALTER TABLE group_device DROP COLUMN IF EXISTS user_id;
RESET ROLE;
