# storage flows

A plain executor with one hourly sweep. No table of blobs: a file's
reference lives inside the encrypted value of the object that owns it, the
key is derived (`g/<group_id>/o/<object_id>/<slot>`), and the bucket's own
lifecycle rule expires what is old. The one table counts declared upload
bytes per group per hour, for the quota.

## An upload (`PresignUpload`)

```mermaid
sequenceDiagram
    participant C as client
    participant S as storage
    participant G as group
    participant B as bucket (via S3_PRIVATE_URL)
    C->>S: PresignUpload (group, key, size)
    S->>S: parse the key: under the group's prefix, a canonical object id, a slot
    S->>G: CheckMembership: admin or member
    S->>S: the slot's cap (config `slot`)
    S->>B: list under the key: it holds no file (else already_exists, nothing counted)
    S->>S: the quota (config `storage_quota`)
    S->>S: add the size to the hour's counter, sum the window, roll back when over
    S-->>C: a presigned PUT, 15 minutes, signed for exactly `size` bytes
    C->>B: PUT the ciphertext
```

The hour row's lock serializes concurrent presigns of one group within the
hour; an upload that would cross the cap is rolled back out of the
counter, so a refusal leaves no trace. The PUT's signature covers
`content-length`, so a client cannot declare one size and send another.

An upload never replaces a file. The key is derived from an object's id,
which every member reads in the log, so a URL for a key that holds a file
would let any member put a byte over it. The refusal is here and not on
the PUT: a presigned `If-None-Match` is a header the uploader must send,
which the clients that are out do not, and the bucket the platform runs
does not honour it. A URL handed out while the key was empty stays good
for its fifteen minutes (`docs/01-deappje/02-storage.md`).

A download is the same check on the key and the member, any role, then a
presigned GET for five minutes. An expired file is the bucket's 404; the client asks
`relay` for the object, whose holders re-upload to the same key.

## Deleting files

- `ObjectDeleted` (from `relay`, per tombstone): list the object's prefix,
  delete each key, `Unfenced`; most objects have no files and the listing
  is empty. A delete that fails is logged; the next tombstone for the same
  object retries (a deleting client re-sends its batch until accepted).
- `PurgeGroupBlobs` (from `group`'s purge pass): list the group's prefix
  (a thousand keys), delete each, list again and answer what is still
  there; the pass calls again until zero.

## Sweep

`expire_usage`, hourly: counters older than 168 hours stop counting.

## Edge cases

| # | Trigger | Code path | Behaviour |
|---|---|---|---|
| 1 | A key outside the caller's group prefix | `parse_key` | `PermissionDenied`, before any other check |
| 2 | A key of another shape: a missing segment, an empty one, `..`, an object id not in canonical form, a slot with other characters | `parse_key` | `InvalidArgument`; nothing of that shape ever reaches the bucket, so the gateway's path normalisation never meets a signed path |
| 3 | A slot the catalog does not know | `handle_presign_upload_request` | `InvalidArgument` |
| 4 | A size over the slot's cap | same | `InvalidArgument`, before the quota is touched |
| 5 | A size that would cross the group's quota | same | `ResourceExhausted`; the counter is rolled back |
| 6 | Two presigns of one group at once | `add_usage` | The hour row's lock serializes them: the sum is exact |
| 7 | No `object-storage` Secret | `Unconfigured` | Presigning answers `Unavailable`; deletes are refused definitively and logged |
| 8 | A refused delete during a purge | `handle_purge_group_blobs_request` | The key still shows in the listing after: `remaining` counts it, the next call retries |
| 9 | A tombstone for an object with no files | `handle_object_deleted` | One empty listing, nothing else |
| 10 | A viewer asks for an upload URL | `uploads` | `PermissionDenied`; nothing is counted against the quota |
| 11 | An upload URL for a key that holds a file, from another member or from its uploader | `key_exists`, `holds_key` | `AlreadyExists`; nothing is counted. The object's other slot, and a longer key that starts with this one, are other files |
| 12 | The bucket does not answer the listing | `key_exists` | `Unavailable`: no URL is handed out for a key that might hold a file |
