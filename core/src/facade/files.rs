//! A file the bucket lost. The bucket keeps a file for 28 days
//! (`docs/01-deappje/02-storage.md`); after that a download answers
//! `not_found`, and the file is wherever a member's device still has it.
//! The plan's way back (`02-relay.md`, "History requests"): the device
//! that misses it asks the relay for the object, which wakes every
//! holder; one of them that still has the bytes claims the request, puts
//! the file back under the same key and completes it; the requester
//! downloads again. The core holds no files (they are the shell's cache),
//! so the holder's half is the shell handing the bytes back:
//!
//! - the requester: `download_file` fails `not_found` → `request_file` →
//!   a later sync names the object in `SyncReport.files_answered` →
//!   `download_file`;
//! - a holder: a sync names the object in `SyncReport.files_wanted` → the
//!   shell finds the bytes it showed → `supply_file`.
//!
//! A file goes back as exactly the bytes its object names (`FileRef`'s
//! hash): the core seals what the shell hands it under the file's own key
//! and nonce and refuses anything that does not come out the same.
//!
//! And a file that is not in the bucket yet: the outbox for files.
//! `upload_file` needs the server, so a photo taken without a network
//! could not be attached at all, while its text waited in the outbox.
//! `attach_file` seals the file at once, answers its reference, and keeps
//! the sealed bytes in the storage (`f/<group>/<object>/<slot>`) for the
//! next sync to upload. Until the file is in the bucket the write of the
//! object that names it is held back in the outbox, and the creates under
//! it with it (`Store::set_held`), so no other device is shown a file it
//! cannot fetch; the rest of the group's outbox goes. `download_file`
//! reads a file that still waits here from the storage, so its own device
//! shows it without a network.

use std::collections::BTreeMap;

use uuid::Uuid;

use super::{Core, CoreError, Inner, ObjectBody};
use crate::api::Code;
use crate::crypto::hash::sha256;
use crate::shell::Storage;
use crate::types::FileRef;

/// An object another device misses the file of: this device holds the
/// object, and is asked to put the file back if it still has the bytes
/// (`supply_file`).
#[derive(Debug, Clone, PartialEq)]
#[cfg_attr(not(target_arch = "wasm32"), derive(uniffi::Record))]
pub struct FileWanted {
    /// The group.
    pub group_id: Uuid,
    /// The object.
    pub object_id: Uuid,
    /// The file the object names: its slot, size and hash.
    pub file: FileRef,
}

/// What became of a `request_file`.
#[derive(Debug, Clone, PartialEq, Eq)]
#[cfg_attr(not(target_arch = "wasm32"), derive(uniffi::Record))]
pub struct FileAnswer {
    /// The group.
    pub group_id: Uuid,
    /// The object.
    pub object_id: Uuid,
    /// Whether a holder put the file back: download it again. Otherwise
    /// nobody did for as long as the relay keeps a request (28 days): no
    /// device that came online still had it.
    pub restored: bool,
}

fn queued_path(group_id: Uuid, object_id: Uuid, slot: &str) -> String {
    format!("f/{group_id}/{object_id}/{slot}")
}

fn request_path(group_id: Uuid, object_id: Uuid) -> String {
    format!("q/{group_id}/{object_id}")
}

/// The files an object names.
pub(super) fn files_of(body: &ObjectBody) -> Vec<FileRef> {
    match body {
        ObjectBody::Photo(photo) => photo.full.iter().cloned().collect(),
        ObjectBody::TicketShare(share) => share.file.iter().cloned().collect(),
        _ => Vec::new(),
    }
}

impl Inner {
    /// The files waiting to be uploaded, by group, object and slot, as
    /// the storage keeps them (`f/<group>/<object>/<slot>`); the bytes
    /// stay there until they are sent.
    pub(super) fn load_file_queue(storage: &dyn Storage) -> std::collections::BTreeSet<(Uuid, Uuid, String)> {
        storage
            .keys("f/".to_owned())
            .into_iter()
            .filter_map(|key| {
                let parts: Vec<&str> = key.split('/').collect();
                Some((parts.get(1)?.parse().ok()?, parts.get(2)?.parse().ok()?, (*parts.get(3)?).to_owned()))
            })
            .collect()
    }

    pub(super) fn drop_queued_file(&mut self, group_id: Uuid, object_id: Uuid, slot: &str) {
        if self.file_queue.remove(&(group_id, object_id, slot.to_owned())) {
            self.storage.delete(queued_path(group_id, object_id, slot));
        }
    }

    pub(super) fn forget_file_queue(&mut self, group_id: Uuid) {
        let gone: Vec<(Uuid, Uuid, String)> = self.file_queue.iter().filter(|(g, _, _)| *g == group_id).cloned().collect();
        for (group_id, object_id, slot) in gone {
            self.drop_queued_file(group_id, object_id, &slot);
        }
    }

    /// A file of an object that still waits here, sealed, when it is the
    /// file the reference names.
    pub(super) fn queued_file(&self, group_id: Uuid, object_id: Uuid, file: &FileRef) -> Option<Vec<u8>> {
        if !self.file_queue.contains(&(group_id, object_id, file.slot.clone())) {
            return None;
        }
        self.storage.get(queued_path(group_id, object_id, &file.slot)).filter(|stored| sha256(stored).as_slice() == file.sha256.as_slice())
    }

    /// One group's turn in a sync, before its log: uploads the files that
    /// wait for it, and says which objects' writes must wait on (the ones
    /// whose file is still not in the bucket). Answers how many files
    /// went, the failures that decide nothing (the file waits for the
    /// next sync), and the objects whose file the server will never take
    /// with why (their writes are the caller's to refuse).
    ///
    /// A waiting file is uploaded only once its object names it: between
    /// `attach_file` and the write that carries its reference a sync may
    /// run. It is dropped when its object is gone or names another file
    /// in the slot. A file the bucket already holds under its key, byte
    /// for byte, is uploaded: its PUT landed and the answer never came. A
    /// viewer uploads nothing and holds nothing back: the relay refuses
    /// the writes, and the files go with their objects.
    pub(super) async fn upload_queued(&mut self, group_id: Uuid) -> (u32, Vec<(Uuid, CoreError)>, Vec<(Uuid, String)>) {
        let (mut uploaded, mut failed, mut refused) = (0, Vec::new(), Vec::new());
        let mut held = std::collections::BTreeSet::new();
        let viewer = self.may_write(group_id).is_err();
        let queued: Vec<(Uuid, String)> = self.file_queue.iter().filter(|(g, _, _)| *g == group_id).map(|(_, object_id, slot)| (*object_id, slot.clone())).collect();
        for (object_id, slot) in queued {
            let Some(view) = self.view(group_id, object_id) else {
                self.drop_queued_file(group_id, object_id, &slot);
                continue;
            };
            let Some(named) = files_of(&view.body).into_iter().find(|f| f.slot == slot) else { continue };
            let Some(stored) = self.queued_file(group_id, object_id, &named) else {
                self.drop_queued_file(group_id, object_id, &slot);
                continue;
            };
            if viewer {
                continue;
            }
            match self.put_blob(group_id, &super::blob_key(group_id, object_id, &slot), stored).await {
                Ok(()) => {
                    self.drop_queued_file(group_id, object_id, &slot);
                    uploaded += 1;
                }
                // The request itself is what storage will not take (a file
                // over its slot's cap, a slot it does not know), or the
                // slot holds another file, which the bucket never replaces:
                // no later sync changes that.
                Err(CoreError::Api { code, detail }) if code == "invalid_argument" || code == "already_exists" => {
                    self.drop_queued_file(group_id, object_id, &slot);
                    refused.push((object_id, detail));
                }
                Err(e) => {
                    held.insert(object_id);
                    failed.push((object_id, e));
                }
            }
        }
        self.store.set_held(group_id, held);
        (uploaded, failed, refused)
    }

    /// The requests this device made for files, by group and object, as
    /// the storage keeps them (`q/<group>/<object>`).
    pub(super) fn load_file_requests(storage: &dyn Storage) -> BTreeMap<(Uuid, Uuid), Uuid> {
        let mut requests = BTreeMap::new();
        for key in storage.keys("q/".to_owned()) {
            let parts: Vec<&str> = key.split('/').collect();
            let (Some(group_id), Some(object_id)) = (parts.get(1).and_then(|s| s.parse::<Uuid>().ok()), parts.get(2).and_then(|s| s.parse::<Uuid>().ok())) else { continue };
            if let Some(request_id) = storage.get(key.clone()).and_then(|b| Uuid::from_slice(&b).ok()) {
                requests.insert((group_id, object_id), request_id);
            }
        }
        requests
    }

    pub(super) fn forget_file_requests(&mut self, group_id: Uuid) {
        let gone: Vec<(Uuid, Uuid)> = self.file_requests.keys().filter(|(g, _)| *g == group_id).copied().collect();
        for (group_id, object_id) in gone {
            self.drop_file_request(group_id, object_id);
        }
    }

    fn drop_file_request(&mut self, group_id: Uuid, object_id: Uuid) {
        if self.file_requests.remove(&(group_id, object_id)).is_some() {
            self.storage.delete(request_path(group_id, object_id));
        }
    }

    /// Reads this device's file requests in a group as the relay has
    /// them: one a holder completed, and one the relay dropped unanswered,
    /// are told and forgotten; the rest wait.
    pub(super) async fn follow_file_requests(&mut self, group_id: Uuid, answered: &mut Vec<FileAnswer>) {
        let mine: Vec<(Uuid, Uuid)> = self.file_requests.iter().filter(|((g, _), _)| *g == group_id).map(|((_, object_id), request_id)| (*object_id, *request_id)).collect();
        for (object_id, request_id) in mine {
            let restored = match crate::relay::Relay::get_history_request(&self.connect, self.device_id, request_id).await {
                Ok(request) if request.status == crate::relay::HistoryStatus::Complete => true,
                Err(e) if e.code == Code::NotFound => false,
                _ => continue,
            };
            self.drop_file_request(group_id, object_id);
            answered.push(FileAnswer { group_id, object_id, restored });
        }
    }

    /// The objects of `files_wanted`, each once, with the file it names.
    pub(super) fn wanted_files(&self, group_id: Uuid, object_ids: &[Uuid]) -> Vec<FileWanted> {
        let mut ids = object_ids.to_vec();
        ids.sort();
        ids.dedup();
        ids.into_iter().filter_map(|object_id| Some(FileWanted { group_id, object_id, file: files_of(&self.view(group_id, object_id)?.body).into_iter().next()? })).collect()
    }
}

#[cfg_attr(not(target_arch = "wasm32"), uniffi::export)]
impl Core {
    /// Attaches a file to an object with or without a network: seals it,
    /// answers its reference at once (the shell puts it into the object's
    /// value, as with `upload_file`) and keeps the sealed bytes in the
    /// device's storage for the next sync to upload. Until the file is in
    /// the bucket, the write of the object that names it waits in the
    /// outbox (`ObjectView.pending`), and so do the objects created under
    /// it; `download_file` answers the file from the storage meanwhile. A
    /// sync says how many files it sent (`SyncReport.files_uploaded`); one
    /// the storage service will never take (over its slot's 25 MiB) is
    /// dropped with the write that names it, said in `writes_refused`.
    /// Attaching again to the same slot replaces what waits. Refused
    /// (`Forbidden`) for a viewer, like every write. `upload_file` stays
    /// for a file that must be in the bucket before the call returns.
    pub async fn attach_file(&self, group_id: Uuid, object_id: Uuid, slot: String, bytes: Vec<u8>) -> Result<FileRef, CoreError> {
        let mut inner = self.inner.lock().await;
        inner.user()?;
        inner.may_write(group_id)?;
        if slot.is_empty() || slot.len() > 32 || !slot.bytes().all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'-' || b == b'_') {
            return Err(CoreError::Invalid { reason: "a slot is lowercase letters, digits, - and _".into() });
        }
        let content_key = inner.rng.bytes32();
        let stored = super::seal_blob(&content_key, group_id, object_id, &slot, &bytes);
        let file = FileRef { slot, sha256: sha256(&stored).to_vec(), size: stored.len() as i64, content_key: content_key.to_vec(), name: String::new(), media_type: String::new() };
        inner.storage.put(queued_path(group_id, object_id, &file.slot), stored);
        inner.file_queue.insert((group_id, object_id, file.slot.clone()));
        Ok(file)
    }

    /// Asks the group's other devices for an object's file, after
    /// `download_file` answered `not_found`: the bucket keeps a file for
    /// 28 days, and after that a member's device that still has it puts it
    /// back. True when holders were asked: a later sync names the object
    /// in `SyncReport.files_answered`, and the request is kept across
    /// restarts (asking again meanwhile asks nobody twice). False when no
    /// other device holds the group: nobody can put it back. `Unknown`
    /// for an object the device does not hold or that never reached the
    /// server, `Invalid` for one that names no file.
    pub async fn request_file(&self, group_id: Uuid, object_id: Uuid) -> Result<bool, CoreError> {
        let mut inner = self.inner.lock().await;
        let inner = &mut *inner;
        let view = inner.view(group_id, object_id).ok_or(CoreError::Unknown { id: object_id })?;
        if files_of(&view.body).is_empty() {
            return Err(CoreError::Invalid { reason: "the object names no file".into() });
        }
        if inner.file_requests.contains_key(&(group_id, object_id)) {
            return Ok(true);
        }
        let mut syncer = crate::sync::Syncer { device_id: inner.device_id, store: &mut inner.store, keyring: &inner.keyring, rng: &mut inner.rng };
        let Some(request_id) = syncer.request_object(&inner.connect, group_id, object_id).await? else { return Ok(false) };
        inner.file_requests.insert((group_id, object_id), request_id);
        inner.storage.put(request_path(group_id, object_id), request_id.as_bytes().to_vec());
        Ok(true)
    }

    /// Puts an object's file back into the bucket for the devices that
    /// asked (`SyncReport.files_wanted`): `bytes` are the file as this
    /// device downloaded or uploaded it, what `download_file` answered.
    /// The core seals them as the object names them and refuses (`Crypto`)
    /// bytes that are not that file: another picture, a resized copy, or a
    /// file uploaded by a core older than this call, whose seal cannot be
    /// made again. Refused (`Forbidden`) for a viewer: answering a request
    /// is the relay's `ClaimHistory` and `PushHistory`, which it takes
    /// only from a role that writes (since 2027-01-01; a viewer's sync
    /// names no file in `files_wanted` either). True when this device
    /// uploaded the file and answered the requests; false when there was
    /// none to answer or another holder took them first, and nothing was
    /// sent.
    pub async fn supply_file(&self, group_id: Uuid, object_id: Uuid, bytes: Vec<u8>) -> Result<bool, CoreError> {
        let mut inner = self.inner.lock().await;
        let inner = &mut *inner;
        inner.may_write(group_id)?;
        let view = inner.view(group_id, object_id).ok_or(CoreError::Unknown { id: object_id })?;
        let file = files_of(&view.body).into_iter().next().ok_or(CoreError::Invalid { reason: "the object names no file".into() })?;
        let content_key: [u8; 32] = file.content_key.as_slice().try_into().map_err(|_| CoreError::Crypto { detail: "a file key is 32 bytes".into() })?;
        let stored = super::seal_blob(&content_key, group_id, object_id, &file.slot, &bytes);
        if sha256(&stored).as_slice() != file.sha256.as_slice() {
            return Err(CoreError::Crypto { detail: "these are not the bytes of the file the object names".into() });
        }
        let mut syncer = crate::sync::Syncer { device_id: inner.device_id, store: &mut inner.store, keyring: &inner.keyring, rng: &mut inner.rng };
        let claimed = syncer.claim_file_requests(&inner.connect, group_id, object_id).await?;
        if claimed.is_empty() {
            return Ok(false);
        }
        inner.put_blob(group_id, &super::blob_key(group_id, object_id, &file.slot), stored).await?;
        let mut syncer = crate::sync::Syncer { device_id: inner.device_id, store: &mut inner.store, keyring: &inner.keyring, rng: &mut inner.rng };
        syncer.complete_file_requests(&inner.connect, group_id, object_id, claimed).await?;
        Ok(true)
    }
}
