//! The core as a shell sees it: one object, [`Core`], holding the device's
//! identity, keys, store and server client behind the seams the shell
//! gave it, with the operations a screen needs (`docs/01-deappje/
//! 01-architecture.md`, "The shells"). On the phones every item here is
//! exported through UniFFI; the browser reaches the same through
//! wasm-bindgen. A shell never parses an object value: it gets and gives
//! [`ObjectBody`], the typed body of one object.
//!
//! One lock guards the state through a whole operation, server calls
//! included: a shell calls the core from one place at a time, and a sync
//! that overlaps a write would otherwise push half of it.

use std::fmt;
use std::sync::Arc;

use async_lock::Mutex;
use uuid::Uuid;

use crate::api::{ApiError, Code};
use crate::connect::{Connect, Membership};
use crate::crypto::CryptoError;
use crate::crypto::aead::{xchacha_open, xchacha_seal};
use crate::crypto::hash::sha256;
use crate::ids;
use crate::invite::{join_link, parse_join_link};
use crate::approval::ApprovalError;
use crate::keyring::{GroupKey, Keyring, Shared};
use crate::keys::{Held, KeyError, KeyEvent, KeyExchange};
use crate::kratos::{Identity, Kratos, KratosError, LoginStart};
use crate::rng::CoreRng;
use crate::schema::{Document, Message as _, Meta, ObjectType, SchemaError};
use crate::shell::{Clock, DeviceKey, DeviceKeyExt as _, Random, Secrets, Storage};
use crate::store::{Op, Phase, Store};
use crate::sync::{Event as SyncEvent, SyncError, Syncer, read_plain};
use crate::transport::{Header, Request, Transport};
use crate::trust::{PinMismatch, fingerprint};
use crate::types::*;

/// The title the general expense pool is written with on first use.
pub const GENERAL_POOL_TITLE: &str = "General";

/// The secret the device's id lives under.
pub const SECRET_DEVICE_ID: &str = "device_id";
/// The secret the session token lives under.
pub const SECRET_SESSION_TOKEN: &str = "session_token";
/// The secret this device's pairing secret lives under, as 64 hexadecimal
/// digits: what its pairing code carries and a wrap made for a scan of it
/// is bound to (`crate::pairing`).
pub const SECRET_PAIRING: &str = "pairing_secret";

/// Why an operation did not go.
#[derive(Debug, Clone, PartialEq, Eq)]
#[cfg_attr(not(target_arch = "wasm32"), derive(uniffi::Error))]
pub enum CoreError {
    /// The server refused or could not be reached.
    Api {
        /// The code, lowercase as the protocol names it.
        code: String,
        /// The message.
        detail: String,
    },
    /// No session: sign in first.
    NotSignedIn,
    /// The device holds no key of the group yet.
    NoKey {
        /// The group.
        group_id: Uuid,
    },
    /// A value its type refuses.
    Invalid {
        /// Why.
        reason: String,
    },
    /// An object the device does not hold.
    Unknown {
        /// The object.
        id: Uuid,
    },
    /// A write this user may not make: a viewer's, an edit of an
    /// append-only object, an edit of another member's post, comment,
    /// message or per-user singleton. Refused before the outbox, with the
    /// answer the server would give at the push.
    Forbidden {
        /// Why.
        reason: String,
    },
    /// Signing in failed.
    Login {
        /// What Kratos said.
        detail: String,
    },
    /// A link that is not an invite link.
    Link,
    /// A cryptographic check failed.
    Crypto {
        /// Which.
        detail: String,
    },
    /// A known device offered another key.
    Pin {
        /// The device.
        device_id: Uuid,
    },
    /// An object a newer version of the app wrote, with fields this one
    /// does not know: it is shown, never rewritten, so none of them is
    /// lost (`01-architecture.md`, "Schemas and versions"). Refused before
    /// the outbox; updating the app makes it editable.
    NewerObject {
        /// The object.
        id: Uuid,
        /// The schema version it was written in.
        schema_version: u32,
        /// The newest this core writes for its type.
        supported_version: u32,
    },
}

impl fmt::Display for CoreError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            CoreError::Api { code, detail } => write!(f, "{code}: {detail}"),
            CoreError::NotSignedIn => f.write_str("not signed in"),
            CoreError::NoKey { group_id } => write!(f, "no key of group {group_id}"),
            CoreError::Invalid { reason } => write!(f, "{reason}"),
            CoreError::Forbidden { reason } => write!(f, "{reason}"),
            CoreError::Unknown { id } => write!(f, "object {id} is not held"),
            CoreError::Login { detail } => write!(f, "sign-in: {detail}"),
            CoreError::Link => f.write_str("not an invite link"),
            CoreError::Crypto { detail } => write!(f, "{detail}"),
            CoreError::Pin { device_id } => write!(f, "device {device_id} offers another key"),
            CoreError::NewerObject { .. } => f.write_str("a newer version of the app wrote this: update the app to change it"),
        }
    }
}

impl std::error::Error for CoreError {}

impl CoreError {
    /// The variant's name as the browser's bindings carry it (`kind`).
    pub fn kind(&self) -> &'static str {
        match self {
            CoreError::Api { .. } => "api",
            CoreError::NotSignedIn => "not_signed_in",
            CoreError::NoKey { .. } => "no_key",
            CoreError::Invalid { .. } => "invalid",
            CoreError::Forbidden { .. } => "forbidden",
            CoreError::Unknown { .. } => "unknown",
            CoreError::Login { .. } => "login",
            CoreError::Link => "link",
            CoreError::Crypto { .. } => "crypto",
            CoreError::Pin { .. } => "pin",
            CoreError::NewerObject { .. } => "newer_object",
        }
    }
}

fn code_name(code: Code) -> &'static str {
    match code {
        Code::InvalidArgument => "invalid_argument",
        Code::FailedPrecondition => "failed_precondition",
        Code::PermissionDenied => "permission_denied",
        Code::NotFound => "not_found",
        Code::AlreadyExists => "already_exists",
        Code::Internal => "internal",
        Code::Unavailable => "unavailable",
    }
}

impl From<ApiError> for CoreError {
    fn from(e: ApiError) -> Self {
        CoreError::Api { code: code_name(e.code).to_owned(), detail: e.message }
    }
}

impl From<KratosError> for CoreError {
    fn from(e: KratosError) -> Self {
        match e {
            KratosError::Unauthenticated => CoreError::NotSignedIn,
            // Nobody answered for the sign-in service: the network or the
            // service is down, which is no failed login and is said the
            // way every other part of the server says it.
            KratosError::Unreachable { detail } => CoreError::Api { code: code_name(Code::Unavailable).to_owned(), detail },
            other => CoreError::Login { detail: other.to_string() },
        }
    }
}

impl From<SyncError> for CoreError {
    fn from(e: SyncError) -> Self {
        match e {
            SyncError::Relay(e) => e.into(),
            SyncError::NoKey { group_id, .. } | SyncError::NoGroupKey { group_id } => CoreError::NoKey { group_id },
            SyncError::Crypto(e) => CoreError::Crypto { detail: e.to_string() },
            SyncError::Envelope(e) => CoreError::Crypto { detail: e.to_string() },
            SyncError::Unknown { id } => CoreError::Unknown { id },
        }
    }
}

impl From<KeyError> for CoreError {
    fn from(e: KeyError) -> Self {
        match e {
            KeyError::Api(e) => e.into(),
            KeyError::Pin(m) => CoreError::Pin { device_id: m.device_id },
            KeyError::NoKey { group_id } => CoreError::NoKey { group_id },
            KeyError::PublicKey { .. } | KeyError::Crypto(_) => CoreError::Crypto { detail: e.to_string() },
        }
    }
}

impl From<SchemaError> for CoreError {
    fn from(e: SchemaError) -> Self {
        CoreError::Invalid { reason: e.to_string() }
    }
}

impl From<CryptoError> for CoreError {
    fn from(e: CryptoError) -> Self {
        CoreError::Crypto { detail: e.to_string() }
    }
}

macro_rules! object_bodies {
    ($( $variant:ident ),* $(,)? ; without $( $hidden:ident ),* $(,)?) => {
        /// The typed body of an object: one variant per type.
        #[derive(Debug, Clone, PartialEq)]
        #[cfg_attr(not(target_arch = "wasm32"), derive(uniffi::Enum))]
        #[derive(serde::Serialize, serde::Deserialize)]
        #[serde(tag = "type", content = "fields")]
        pub enum ObjectBody {
            $( #[allow(missing_docs)] $variant($variant), )*
        }

        impl ObjectBody {
            /// The type.
            pub fn object_type(&self) -> ObjectType {
                match self {
                    $( ObjectBody::$variant(_) => ObjectType::$variant, )*
                }
            }

            /// The body's own fields on the wire, after the common ones.
            fn body_fields(&self) -> Vec<crate::wire::Field> {
                match self {
                    $( ObjectBody::$variant(b) => b.to_fields(), )*
                }
            }

            /// The body's invariants.
            fn validate(&self) -> Result<(), crate::schema::Invalid> {
                match self {
                    $( ObjectBody::$variant(b) => crate::schema::Object::validate(b), )*
                }
            }

            /// A body of the type from decoded fields; none for fields that
            /// are not a value of the type, and for a type no screen gets as
            /// a body (a position, which only `live_locations` answers).
            fn from_fields(object_type: ObjectType, fields: &[crate::wire::Field]) -> Option<ObjectBody> {
                match object_type {
                    $( ObjectType::$variant => <$variant as crate::schema::Message>::from_fields(fields).ok().map(ObjectBody::$variant), )*
                    $( ObjectType::$hidden => None, )*
                }
            }
        }
    };
}

// A type left out of `ObjectBody` is in no `ObjectView`, so in no list,
// timeline, unread count or export: a position (`08-map.md`, L7). It is
// also a variant no shell has to match.
object_bodies! {
    GroupProfile, MemberProfile, InviteSecret, Post, Photo, Album, Comment, Reaction, TodoList, TodoItem, Note, NoteUpdate,
    Expense, Settlement, TicketShare, ExpensePool, Event, Poll, Vote, Message, Venue;
    without Location,
}

/// An object as a screen shows it.
#[derive(Debug, Clone, PartialEq)]
#[cfg_attr(not(target_arch = "wasm32"), derive(uniffi::Record))]
#[derive(serde::Serialize, serde::Deserialize)]
pub struct ObjectView {
    /// The object.
    pub id: Uuid,
    /// Its parent, if any.
    pub parent_id: Option<Uuid>,
    /// Who created it.
    pub author: Uuid,
    /// When.
    pub authored_at_ms: i64,
    /// When it was last edited.
    pub edited_at_ms: i64,
    /// Its seq on the server; 0 while a create is not yet accepted.
    pub seq: i64,
    /// Whether a write of this device is not yet accepted.
    pub pending: bool,
    /// The body.
    pub body: ObjectBody,
}

/// A group as the device knows it.
#[derive(Debug, Clone, PartialEq, Eq)]
#[cfg_attr(not(target_arch = "wasm32"), derive(uniffi::Record))]
pub struct GroupView {
    /// The group.
    pub id: Uuid,
    /// Its parent, for a subgroup.
    pub parent_group_id: Option<Uuid>,
    /// Whether the device holds a key: without one it can read nothing.
    pub holds_keys: bool,
    /// `new`, `catching_up` or `holder`: where the device stands in the
    /// group's log.
    pub phase: String,
    /// The caller's role in it: `admin`, `member` or `viewer`; empty when
    /// the server did not say (an older server).
    pub role: String,
}

/// What joining through a link did.
#[derive(Debug, Clone, PartialEq, Eq)]
#[cfg_attr(not(target_arch = "wasm32"), derive(uniffi::Record))]
pub struct JoinResult {
    /// The group joined.
    pub group_id: Uuid,
    /// The key request made, waiting for a holder's approval.
    pub request_id: Uuid,
}

/// A key request as the approving screen shows it.
#[derive(Debug, Clone, PartialEq, Eq)]
#[cfg_attr(not(target_arch = "wasm32"), derive(uniffi::Record))]
pub struct PendingRequestView {
    /// The request.
    pub request_id: Uuid,
    /// The group.
    pub group_id: Uuid,
    /// The device asking.
    pub device_id: Uuid,
    /// Its user.
    pub user_id: Uuid,
    /// Its platform.
    pub platform: String,
    /// What the requesting device shows on its screen.
    pub fingerprint: String,
    /// Whether the invite it came through vouches for it; none when it
    /// came through no invite this device knows.
    pub invite_verified: Option<bool>,
    /// When it was made.
    pub created_at_ms: i64,
    /// Whether a tap cannot approve it (`approve_key_request` answers
    /// `NeedsPairing`): no invite this device holds vouches for it, and
    /// the group is no subgroup whose parent's key this device holds, so
    /// there is nothing to bind its keys to. Such a device is approved by
    /// scanning or pasting its pairing code (`approve_pairing`).
    pub needs_pairing: bool,
}

/// A device that holds a group's keys, as the members' screen lists it.
#[derive(Debug, Clone, PartialEq, Eq)]
#[cfg_attr(not(target_arch = "wasm32"), derive(uniffi::Record))]
pub struct DeviceView {
    /// The device.
    pub device_id: Uuid,
    /// Its user.
    pub user_id: Uuid,
    /// `ios`, `android` or `web`.
    pub platform: String,
    /// The fingerprint of its public key, what its own screen shows.
    pub fingerprint: String,
    /// Whether it is the device asking.
    pub this_device: bool,
}

/// A write parked because its rebase broke the type's invariants.
#[derive(Debug, Clone, PartialEq, Eq)]
#[cfg_attr(not(target_arch = "wasm32"), derive(uniffi::Record))]
pub struct InvalidWrite {
    /// The group.
    pub group_id: Uuid,
    /// The object.
    pub object_id: Uuid,
    /// Why.
    pub reason: String,
}

/// An edit dropped at sync: its object was deleted meanwhile.
#[derive(Debug, Clone, PartialEq, Eq)]
#[cfg_attr(not(target_arch = "wasm32"), derive(uniffi::Record))]
pub struct DroppedEdit {
    /// The group.
    pub group_id: Uuid,
    /// The object.
    pub object_id: Uuid,
}

/// A write the server refused for good at sync: it left the outbox, and
/// the object is as the server has it again (a new object is gone, an
/// edit is undone, a deleted object is back).
#[derive(Debug, Clone, PartialEq)]
#[cfg_attr(not(target_arch = "wasm32"), derive(uniffi::Record))]
pub struct RefusedWrite {
    /// The group.
    pub group_id: Uuid,
    /// The object.
    pub object_id: Uuid,
    /// `create`, `edit` or `delete`.
    pub write: String,
    /// Why, in the server's words.
    pub reason: String,
    /// What this device had written, for a create and an edit, so the
    /// screen can still show the words that did not go; none for a delete,
    /// and when the device can no longer read it.
    pub body: Option<ObjectBody>,
    /// For a note's writing (a `note_update`, whose body is bytes no shell
    /// reads), the note's text with it, as the person had it: the words a
    /// screen shows for what did not go. None for any other write.
    pub text: Option<String>,
}

/// A note open in an editor (`open_note`, `save_note_session`): the
/// session an editor continues from and the text it shows.
#[derive(Debug, Clone, PartialEq, Eq)]
#[cfg_attr(not(target_arch = "wasm32"), derive(uniffi::Record))]
pub struct NoteSession {
    /// The session: what the text stands on, kept by the core while the
    /// app runs. Hand it to the next `save_note_session`.
    pub session_id: Uuid,
    /// The note's text with everything this device holds merged in: what
    /// the editor shows from here on.
    pub text: String,
    /// Whether the save wrote a `note_update` (false from `open_note`, and
    /// when the text handed in changed nothing).
    pub saved: bool,
    /// Whether `text` differs from the text handed in: someone else's
    /// change, pulled by a sync since the editor began, is in it.
    pub merged: bool,
}

/// How many note sessions the core keeps; opening one more closes the
/// oldest.
pub const NOTE_SESSIONS: usize = 64;

/// What an open editor's text stands on.
struct NoteBase {
    group_id: Uuid,
    note_id: Uuid,
    /// The `note_update` children the text was read from, and the ones
    /// this session wrote since.
    updates: std::collections::BTreeSet<Uuid>,
    /// The order sessions were opened in, for closing the oldest.
    opened: u64,
}

/// A known device offering another public key: shown, never adopted.
#[derive(Debug, Clone, PartialEq, Eq)]
#[cfg_attr(not(target_arch = "wasm32"), derive(uniffi::Record))]
pub struct PinAlert {
    /// The device.
    pub device_id: Uuid,
    /// The fingerprint pinned.
    pub pinned: String,
    /// The fingerprint offered.
    pub offered: String,
}

/// Messages a sync deleted because they outlived the group's
/// `message_retention_months`: this device was the first to notice.
#[derive(Debug, Clone, PartialEq, Eq)]
#[cfg_attr(not(target_arch = "wasm32"), derive(uniffi::Record))]
pub struct RetentionSweep {
    /// The group.
    pub group_id: Uuid,
    /// How many messages went, thread replies under them included; their
    /// photos, comments and reactions went with them.
    pub messages: u32,
}

/// A group this device holds rows or keys of that is not the user's any
/// more.
#[derive(Debug, Clone, PartialEq, Eq)]
#[cfg_attr(not(target_arch = "wasm32"), derive(uniffi::Record))]
pub struct GoneGroup {
    /// The group.
    pub group_id: Uuid,
    /// Whether an admin deleted it; otherwise the user left it on another
    /// device or was removed from it.
    pub deleted: bool,
}

/// What kind of failure stopped part of a sync: what a shell words, and
/// how it tells an outage, which it shows as offline, from an answer.
/// The kinds are the ones the core tells apart by the server's code; a
/// session that ended fails the whole `sync` before any group (an `Api`
/// error with `permission_denied`, as now), so a report seldom holds one.
#[derive(Debug, Clone, PartialEq, Eq)]
#[cfg_attr(not(target_arch = "wasm32"), derive(uniffi::Enum))]
pub enum SyncFailureKind {
    /// The server could not be reached (`unavailable`): nothing was
    /// decided, what waits stays in the outbox, and the next sync tries
    /// again.
    Unreachable,
    /// The server was reached and failed (`internal`): nothing was
    /// decided either, and the next sync tries again.
    ServerFailed {
        /// What it said.
        detail: String,
    },
    /// The server answered no: `permission_denied` (the caller is not, or
    /// no longer, a member, or the session ended meanwhile), `not_found`,
    /// `invalid_argument`, `failed_precondition`.
    Refused {
        /// The code, lowercase as the protocol names it.
        code: String,
        /// The server's words.
        detail: String,
    },
    /// The device holds no key the step needed (it waits for a holder).
    NoKey,
    /// Anything else (a value that did not open, a changed device key),
    /// with its words.
    Other {
        /// What failed.
        detail: String,
    },
}

impl SyncFailureKind {
    /// The kind of a failure as the core's error says it.
    fn of(e: &CoreError) -> SyncFailureKind {
        match e {
            CoreError::Api { code, .. } if code == "unavailable" => SyncFailureKind::Unreachable,
            CoreError::Api { code, detail } if code == "internal" => SyncFailureKind::ServerFailed { detail: detail.clone() },
            CoreError::Api { code, detail } => SyncFailureKind::Refused { code: code.clone(), detail: detail.clone() },
            CoreError::NoKey { .. } => SyncFailureKind::NoKey,
            other => SyncFailureKind::Other { detail: other.to_string() },
        }
    }
}

/// A part of a sync that did not go; the rest went on.
#[derive(Debug, Clone, PartialEq, Eq)]
#[cfg_attr(not(target_arch = "wasm32"), derive(uniffi::Record))]
pub struct SyncFailure {
    /// The group it was for, when it was for one.
    pub group_id: Option<Uuid>,
    /// What kind of failure.
    pub kind: SyncFailureKind,
}

/// What a sync did.
#[derive(Debug, Clone, Default, PartialEq)]
#[cfg_attr(not(target_arch = "wasm32"), derive(uniffi::Record))]
pub struct SyncReport {
    /// Groups whose rows changed: re-read them.
    pub changed: Vec<Uuid>,
    /// Groups this device now holds a key for that it did not before.
    pub keys_received: Vec<Uuid>,
    /// Groups the device threw away and is fetching again.
    pub started_over: Vec<Uuid>,
    /// Writes waiting for the user.
    pub invalid: Vec<InvalidWrite>,
    /// Known devices offering other keys.
    pub pin_alerts: Vec<PinAlert>,
    /// Groups where a sync failed, with why, as text; the rest went on.
    /// The same failures as `failures`, with the step that failed (which
    /// file, which push) and the error's own words: a line for a log and
    /// for the tests that pin a failure to its object. A shell words what
    /// it shows from `failures`, never from this.
    pub failed: Vec<String>,
    /// What did not go, by group and kind: one per line of `failed`.
    pub failures: Vec<SyncFailure>,
    /// History requests this device served, one upload each.
    pub history_served: u32,
    /// Edits dropped because their object was deleted meanwhile.
    pub edits_dropped: Vec<DroppedEdit>,
    /// Messages this sync deleted for their age, per group
    /// (`group_profile.message_retention_months`); empty when another
    /// device got there first or nothing was due.
    pub retention_swept: Vec<RetentionSweep>,
    /// Groups this device holds that are not the user's any more, told
    /// once per run of the app: deleted by an admin, or left or removed
    /// from elsewhere. What the device holds of them stays (member devices
    /// are the store; it can still be exported) until `forget_group`.
    pub groups_gone: Vec<GoneGroup>,
    /// Writes the server refused for good, each with its object and why: a
    /// write queued by a member who is a viewer by the time it is pushed,
    /// a value the server will never take. They left the outbox; anything
    /// that may still land (an outage, a failing server) stays in it.
    pub writes_refused: Vec<RefusedWrite>,
    /// Objects another device misses the file of (the bucket keeps a file
    /// for 28 days) and this device holds: where the shell still has the
    /// bytes, `supply_file` puts the file back. Told at every sync until
    /// a holder has.
    pub files_wanted: Vec<FileWanted>,
    /// What became of this device's `request_file`s: a holder put the file
    /// back (download it again), or nobody did while the relay kept the
    /// request.
    pub files_answered: Vec<FileAnswer>,
    /// Groups this sync minted the next key generation for, because
    /// someone who was a member under the last one is gone: what is
    /// written from here on is not theirs to read. The other holders
    /// receive it at their next sync (`keys_received`).
    pub keys_rotated: Vec<Uuid>,
    /// How many files attached with `attach_file` this sync put into the
    /// bucket; the writes that name them went with it.
    pub files_uploaded: u32,
    /// Groups where this device's sharing of its position reached its end
    /// in this sync: the position was taken down, and the notice goes.
    pub sharing_ended: Vec<Uuid>,
}

impl SyncReport {
    /// A part of the sync that failed: its line in `failed` (the group, the
    /// step when it has a name, the error) and its kind in `failures`.
    fn fail(&mut self, group_id: Uuid, step: &str, e: impl Into<CoreError> + fmt::Display) {
        self.failed.push(if step.is_empty() { format!("{group_id}: {e}") } else { format!("{group_id}: {step}: {e}") });
        self.failures.push(SyncFailure { group_id: Some(group_id), kind: SyncFailureKind::of(&e.into()) });
    }
}

/// A file stored in the bucket, as [`FileRef`] in its object.
fn blob_aad(group_id: Uuid, object_id: Uuid, slot: &str) -> Vec<u8> {
    let mut aad = group_id.as_bytes().to_vec();
    aad.extend_from_slice(object_id.as_bytes());
    aad.extend_from_slice(slot.as_bytes());
    aad
}

/// A body out of an object's plaintext, when it parses.
fn body_of(object_type: ObjectType, plain: &[u8]) -> Option<ObjectBody> {
    ObjectBody::from_fields(object_type, &crate::wire::decode(plain).ok()?)
}

/// The nonce a file is sealed under: the first 24 bytes of SHA-256 over
/// a label and the file's own key. A file has a key of its own, used for
/// nothing else, so any one nonce is safe under it; deriving it lets
/// every device that has the file's bytes and its `FileRef` make the
/// very bytes the bucket held again, which is how a file comes back
/// after the bucket's 28 days (`facade/files.rs`). The nonce is still the
/// first 24 bytes in the bucket, and a download reads it from there: a
/// file sealed under a random one, as before, opens all the same.
fn blob_nonce(content_key: &[u8; 32]) -> [u8; 24] {
    let mut input = b"deappje file nonce".to_vec();
    input.extend_from_slice(content_key);
    let mut nonce = [0u8; 24];
    nonce.copy_from_slice(&sha256(&input)[..24]);
    nonce
}

/// A file as the bucket holds it: nonce ‖ ciphertext, under the file's
/// own key, bound to its group, object and slot.
fn seal_blob(content_key: &[u8; 32], group_id: Uuid, object_id: Uuid, slot: &str, bytes: &[u8]) -> Vec<u8> {
    let nonce = blob_nonce(content_key);
    let mut stored = nonce.to_vec();
    stored.extend_from_slice(&xchacha_seal(content_key, &nonce, &blob_aad(group_id, object_id, slot), bytes));
    stored
}

/// The bucket key of a slot.
pub fn blob_key(group_id: Uuid, object_id: Uuid, slot: &str) -> String {
    format!("g/{group_id}/o/{object_id}/{slot}")
}

struct Inner {
    device_id: Uuid,
    user_id: Option<Uuid>,
    device_key: Arc<dyn DeviceKey>,
    clock: Arc<dyn Clock>,
    secrets: Arc<dyn Secrets>,
    storage: Arc<dyn Storage>,
    store: Store,
    keyring: Keyring,
    pins: crate::trust::Pins,
    rng: CoreRng,
    connect: Connect<Arc<dyn Transport>>,
    /// The caller's role in every group the server last listed
    /// (`list_groups`, `create_group`, `join`), empty where it named none,
    /// kept in the storage: what refuses a viewer's write locally, and
    /// what the groups are when the server cannot be reached.
    roles: std::collections::BTreeMap<Uuid, String>,
    /// A subgroup's parent, as the device first heard it, kept in the
    /// storage: what puts a subgroup's activity in its parent's timeline
    /// offline, and the group whose key a subgroup's wrap may be bound to.
    parents: std::collections::BTreeMap<Uuid, Uuid>,
    /// Per group, the invite this device joined it through and that
    /// invite's secret, kept in the storage until the group's first keys
    /// are here: what a wrap made by whoever approves the join is bound
    /// to.
    joined: std::collections::BTreeMap<Uuid, (Uuid, crate::invite::InviteSecret)>,
    /// The devices whose wraps in the first format are still opened
    /// (`Held::vouched`): the ones pinned here before 2027-01-01.
    vouched: std::collections::BTreeSet<Uuid>,
    /// What this device has seen of each group it holds, kept in the
    /// storage and never synced: the unread counts' memory.
    seen: std::collections::BTreeMap<Uuid, crate::unread::Seen>,
    /// Groups the device holds that are not the user's any more, and
    /// whether they were deleted: asked about once, not at every sync, and
    /// what `forget_group` may drop.
    gone: std::collections::BTreeMap<Uuid, bool>,
    /// The notes open in editors, by session: memory only, an editor does
    /// not outlive the app.
    note_sessions: std::collections::BTreeMap<Uuid, NoteBase>,
    note_sessions_opened: u64,
    /// The requests this device made for files the bucket lost, by group
    /// and object, kept in the storage until a holder answers.
    file_requests: std::collections::BTreeMap<(Uuid, Uuid), Uuid>,
    /// The files attached and not yet in the bucket, by group, object and
    /// slot; their sealed bytes are in the storage.
    file_queue: std::collections::BTreeSet<(Uuid, Uuid, String)>,
    /// The groups this device shares its position in, and until when,
    /// kept in the storage and never synced (`facade/location.rs`).
    sharing: std::collections::BTreeMap<Uuid, i64>,
}

fn key_path(group_id: Uuid, key_id: u32) -> String {
    format!("k/{group_id}/{key_id}")
}

fn pin_path(device_id: Uuid) -> String {
    format!("p/{device_id}")
}

fn parent_path(group_id: Uuid) -> String {
    format!("t/{group_id}")
}

fn joined_path(group_id: Uuid) -> String {
    format!("j/{group_id}")
}

/// Where the wrap format this store has been opened with is kept: its
/// number, then the devices whose wraps of the first format are still
/// opened, sixteen bytes each.
const WRAP_FORMAT_PATH: &str = "v";

/// What this device shares with one that asks for a group's keys, for the
/// wraps of an approval by tap.
enum Grant {
    /// The invite the request came through, whose secret this device
    /// holds and whose tag the request carries.
    Invite(Uuid, crate::invite::InviteSecret),
    /// The parent's key, for a subgroup: its group, generation and key.
    Parent(Uuid, u32, GroupKey),
}

impl Grant {
    fn shared(&self) -> Shared<'_> {
        match self {
            Grant::Invite(invite_id, secret) => Shared::Invite { invite_id: *invite_id, secret: secret.bytes() },
            Grant::Parent(group_id, key_id, key) => Shared::Parent { group_id: *group_id, key_id: *key_id, key },
        }
    }
}

impl Inner {
    fn now(&self) -> i64 {
        self.clock.now_ms()
    }

    fn user(&self) -> Result<Uuid, CoreError> {
        self.user_id.ok_or(CoreError::NotSignedIn)
    }

    fn syncer(&mut self) -> Syncer<'_> {
        Syncer { device_id: self.device_id, store: &mut self.store, keyring: &self.keyring, rng: &mut self.rng }
    }

    /// Writes every key the device holds of a group, and every pin. A
    /// key is its 32 bytes and, where it is known, the 16 of the device it
    /// came from; a key its generation held before is under
    /// `k/<group>/<key id>/<n>`.
    fn persist_trust(&self, group_id: Option<Uuid>) {
        let groups = group_id.map_or_else(|| self.keyring.groups(), |g| vec![g]);
        for g in groups {
            for key_id in self.keyring.key_ids(g) {
                if let Some(key) = self.keyring.get(g, key_id) {
                    let mut record = key.bytes().to_vec();
                    if let Some(wrapper) = self.keyring.wrapper(g, key_id) {
                        record.extend_from_slice(wrapper.as_bytes());
                    }
                    if self.storage.get(key_path(g, key_id)).as_deref() != Some(record.as_slice()) {
                        self.storage.put(key_path(g, key_id), record);
                    }
                }
                for (n, key) in self.keyring.superseded(g, key_id).iter().enumerate() {
                    let path = format!("{}/{n}", key_path(g, key_id));
                    if self.storage.get(path.clone()).is_none() {
                        self.storage.put(path, key.bytes().to_vec());
                    }
                }
            }
        }
        for (device, pk) in self.pins.iter() {
            self.storage.put(pin_path(*device), pk.to_vec());
        }
    }

    /// What this device holds that a wrap for it may be bound to, beside
    /// its keyring.
    fn held(&self) -> Held {
        Held { joined: self.joined.clone(), pairing: self.pairing_secret(), parents: self.parents.clone(), vouched: self.vouched.clone() }
    }

    /// This device's pairing secret, when it has made one.
    fn pairing_secret(&self) -> Option<[u8; 32]> {
        crate::pairing::unhex(&self.secrets.get_secret(SECRET_PAIRING.to_owned())?)
    }

    /// This device's pairing secret, minted the first time it is asked
    /// for and kept in the secrets.
    fn ensure_pairing_secret(&mut self) -> [u8; 32] {
        if let Some(secret) = self.pairing_secret() {
            return secret;
        }
        let secret = self.rng.bytes32();
        self.secrets.set_secret(SECRET_PAIRING.to_owned(), crate::pairing::hex(&secret));
        secret
    }

    /// The devices whose wraps in the first format are still opened: the
    /// ones this device had pinned the first time it was opened by a core
    /// that binds its wraps. Written once; a store that starts under this
    /// core names none, and none is ever added.
    fn load_vouched(storage: &dyn Storage, pins: &crate::trust::Pins) -> std::collections::BTreeSet<Uuid> {
        if let Some(record) = storage.get(WRAP_FORMAT_PATH.to_owned()) {
            return record.get(1..).unwrap_or_default().chunks(16).filter_map(|c| Uuid::from_slice(c).ok()).collect();
        }
        let vouched: std::collections::BTreeSet<Uuid> = pins.iter().map(|(device, _)| *device).collect();
        let mut record = vec![crate::keyring::WRAP_V2];
        for device in &vouched {
            record.extend_from_slice(device.as_bytes());
        }
        storage.put(WRAP_FORMAT_PATH.to_owned(), record);
        vouched
    }

    fn load_joined(storage: &dyn Storage) -> std::collections::BTreeMap<Uuid, (Uuid, crate::invite::InviteSecret)> {
        let mut joined = std::collections::BTreeMap::new();
        for key in storage.keys("j/".to_owned()) {
            let Some(group_id) = key.strip_prefix("j/").and_then(|s| s.parse::<Uuid>().ok()) else { continue };
            let Some(record) = storage.get(key.clone()) else { continue };
            if let (Some(invite_id), Some(secret)) = (record.get(..16).and_then(|b| Uuid::from_slice(b).ok()), record.get(16..).and_then(|b| <[u8; 16]>::try_from(b).ok())) {
                joined.insert(group_id, (invite_id, crate::invite::InviteSecret::from_bytes(secret)));
            }
        }
        joined
    }

    /// Keeps the invite a group was joined through, for the wraps of
    /// whoever approves the join.
    fn remember_joined(&mut self, group_id: Uuid, invite_id: Uuid, secret: crate::invite::InviteSecret) {
        let mut record = invite_id.as_bytes().to_vec();
        record.extend_from_slice(secret.bytes());
        self.storage.put(joined_path(group_id), record);
        self.joined.insert(group_id, (invite_id, secret));
    }

    fn forget_joined(&mut self, group_id: Uuid) {
        if self.joined.remove(&group_id).is_some() {
            self.storage.delete(joined_path(group_id));
        }
    }

    /// An invite's secret is what a first key is taken on, and everyone
    /// the link reached holds it: once keys of the group have come it has
    /// done its work and is dropped.
    fn settle_joined(&mut self, received: &[Uuid]) {
        for group_id in received {
            self.forget_joined(*group_id);
        }
    }

    /// The parent's key a subgroup's wrap is bound to: the newest this
    /// device holds of the parent it knows the group to have.
    fn parent_grant(&self, group_id: Uuid) -> Option<Grant> {
        let parent = self.parents.get(&group_id).copied().filter(|p| *p != group_id)?;
        let (key_id, key) = self.keyring.latest(parent)?;
        Some(Grant::Parent(parent, key_id, key.clone()))
    }

    /// What a tap may bind a request's keys to: the invite it came
    /// through when its tag is that invite's, else the parent's key for a
    /// subgroup; nothing otherwise.
    fn grant_for(&self, p: &crate::keys::PendingRequest, secrets: &[(Uuid, crate::invite::InviteSecret)]) -> Option<Grant> {
        if p.invite_verified == Some(true)
            && let Some(invite_id) = p.request.invite_id
            && let Some((_, secret)) = secrets.iter().find(|(id, _)| *id == invite_id)
        {
            return Some(Grant::Invite(invite_id, secret.clone()));
        }
        self.parent_grant(p.request.group_id)
    }

    /// A request as the approving screen shows it.
    fn pending_view(&self, p: crate::keys::PendingRequest, secrets: &[(Uuid, crate::invite::InviteSecret)]) -> PendingRequestView {
        let needs_pairing = self.grant_for(&p, secrets).is_none();
        PendingRequestView {
            request_id: p.request.id,
            group_id: p.request.group_id,
            device_id: p.request.device.id,
            user_id: p.request.device.user_id,
            platform: p.request.device.platform,
            fingerprint: p.fingerprint,
            invite_verified: p.invite_verified,
            created_at_ms: p.request.created_at_ms,
            needs_pairing,
        }
    }

    fn load_trust(storage: &dyn Storage, keyring: &mut Keyring, pins: &mut crate::trust::Pins) {
        // The keys held first, then the ones their generations held
        // before (`k/<group>/<key id>/<n>`).
        let mut paths = storage.keys("k/".to_owned());
        paths.sort_by_key(|key| key.matches('/').count());
        for key in paths {
            let parts: Vec<&str> = key.split('/').collect();
            let (Some(g), Some(k)) = (parts.get(1).and_then(|s| s.parse::<Uuid>().ok()), parts.get(2).and_then(|s| s.parse::<u32>().ok())) else { continue };
            let Some(record) = storage.get(key.clone()) else { continue };
            let Some(bytes) = record.get(..32).and_then(|b| <[u8; 32]>::try_from(b).ok()) else { continue };
            let group_key = GroupKey::from_bytes(bytes);
            if parts.len() > 3 {
                keyring.keep_superseded(g, k, group_key);
            } else if let Some(wrapper) = record.get(32..).and_then(|b| Uuid::from_slice(b).ok()) {
                keyring.insert_from(g, k, group_key, wrapper);
            } else if record.len() == 32 {
                keyring.insert(g, k, group_key);
            }
        }
        for key in storage.keys("p/".to_owned()) {
            let Some(d) = key.strip_prefix("p/").and_then(|s| s.parse::<Uuid>().ok()) else { continue };
            if let Some(pk) = storage.get(key.clone()).and_then(|b| <[u8; 32]>::try_from(b).ok()) {
                pins.accept(d, pk);
            }
        }
    }

    /// The invite secrets the device holds, by invite: the groups'
    /// `invite_secret` objects.
    fn invite_secrets(&self) -> Vec<(Uuid, crate::invite::InviteSecret)> {
        let mut out = Vec::new();
        for g in self.store.groups() {
            let Some(group) = self.store.group(g) else { continue };
            for (id, row) in &group.rows {
                if row.deleted || row.object_type != Some(ObjectType::InviteSecret) {
                    continue;
                }
                let Ok(Some(plain)) = read_plain(&self.store, &self.keyring, g, *id) else { continue };
                if let Ok(doc) = Document::<InviteSecret>::decode(&plain)
                    && let Ok(bytes) = <[u8; 16]>::try_from(doc.body.secret.as_slice())
                {
                    out.push((doc.body.invite_id, crate::invite::InviteSecret::from_bytes(bytes)));
                }
            }
        }
        out
    }

    /// Keeps what the server said: the groups the caller is in (a group
    /// it did not list is not the caller's any more), the caller's role in
    /// each, and which group is whose subgroup.
    fn remember_roles(&mut self, groups: &[crate::connect::Group]) {
        let unlisted: Vec<Uuid> = self.roles.keys().filter(|id| !groups.iter().any(|g| g.id == **id)).copied().collect();
        for group_id in unlisted {
            self.forget_heard(group_id);
        }
        for g in groups {
            // A server that names no role (an older one) does not unsay
            // one the device was told.
            if !g.role.is_empty() || !self.roles.contains_key(&g.id) {
                self.set_role(g.id, &g.role);
            }
            // A group whose key is here keeps the parent it had when the
            // key came, or none: the server does not give it one later.
            if let Some(parent) = g.parent_group_id
                && !self.keyring.holds(g.id)
            {
                self.remember_parent(g.id, parent);
            }
        }
    }

    /// A subgroup's parent, the first time it is heard: a group's parent
    /// never changes and no group is its own, so what is said against
    /// that is not taken. A subgroup's keys may be wrapped under its
    /// parent's (`02-device.md`), which is why the server's later word on
    /// it counts for nothing.
    fn remember_parent(&mut self, group_id: Uuid, parent: Uuid) {
        if parent == group_id || self.parents.contains_key(&group_id) {
            return;
        }
        self.parents.insert(group_id, parent);
        self.storage.put(parent_path(group_id), parent.as_bytes().to_vec());
    }

    fn load_parents(storage: &dyn Storage) -> std::collections::BTreeMap<Uuid, Uuid> {
        let mut parents = std::collections::BTreeMap::new();
        for key in storage.keys("t/".to_owned()) {
            let Some(group_id) = key.strip_prefix("t/").and_then(|s| s.parse::<Uuid>().ok()) else { continue };
            if let Some(parent) = storage.get(key.clone()).and_then(|b| Uuid::from_slice(&b).ok()) {
                parents.insert(group_id, parent);
            }
        }
        parents
    }

    /// Forgets a group entirely: its rows and outbox, its keys, and what
    /// the device kept beside them. What leaving it, its deletion and the
    /// removal of this device all end in.
    fn forget_group(&mut self, group_id: Uuid) {
        self.store.forget_group(group_id);
        self.keyring.forget_group(group_id);
        for key in self.storage.keys(format!("k/{group_id}/")) {
            self.storage.delete(key);
        }
        self.forget_local(group_id);
    }

    /// Forgets every group the device holds rows or keys of.
    fn forget_every_group(&mut self) {
        let mut groups = self.store.groups();
        groups.extend(self.keyring.groups());
        groups.extend(self.parents.keys().copied());
        // And the groups it only heard of: listed by the server, nothing
        // held yet.
        groups.extend(self.roles.keys().copied());
        groups.sort();
        groups.dedup();
        for group_id in groups {
            self.forget_group(group_id);
        }
    }

    /// The group and every subgroup under it that the device knows of.
    fn subtree(&self, group_id: Uuid) -> Vec<Uuid> {
        let mut out = vec![group_id];
        let mut at = 0;
        while at < out.len() {
            let parent = out[at];
            let children: Vec<Uuid> = self.parents.iter().filter(|(child, p)| **p == parent && !out.contains(child)).map(|(child, _)| *child).collect();
            out.extend(children);
            at += 1;
        }
        out
    }

    /// Everything the device keeps of a group beside its rows and keys.
    fn forget_local(&mut self, group_id: Uuid) {
        self.note_sessions.retain(|_, s| s.group_id != group_id);
        self.forget_file_requests(group_id);
        self.forget_file_queue(group_id);
        self.forget_generation(group_id);
        self.forget_heard(group_id);
        self.forget_joined(group_id);
        if self.parents.remove(&group_id).is_some() {
            self.storage.delete(parent_path(group_id));
        }
        self.forget_seen(group_id);
        self.forget_sharing(group_id);
    }

    /// The group and the subgroups under it that the device holds, the
    /// group first.
    fn with_subgroups(&self, group_id: Uuid) -> Vec<Uuid> {
        self.subtree(group_id).into_iter().filter(|g| *g == group_id || self.store.group(*g).is_some()).collect()
    }

    /// Every live object of a group this device can read.
    fn views(&self, group_id: Uuid) -> Vec<ObjectView> {
        let Some(group) = self.store.group(group_id) else { return Vec::new() };
        group.rows.keys().filter_map(|id| self.view(group_id, *id)).collect()
    }

    /// Folds what a group's sync did into the report; whether the group's
    /// rows changed.
    fn fold_events(&mut self, group_id: Uuid, events: Vec<SyncEvent>, report: &mut SyncReport) -> bool {
        let mut changed = false;
        for e in events {
            match e {
                SyncEvent::Applied { .. } | SyncEvent::BecameHolder => changed = true,
                SyncEvent::Accepted { id, seq } => {
                    self.own_write(group_id, id, seq);
                    changed = true;
                }
                SyncEvent::EditDropped { id } => {
                    report.edits_dropped.push(DroppedEdit { group_id, object_id: id });
                    changed = true;
                }
                SyncEvent::Invalid { id, reason } => report.invalid.push(InvalidWrite { group_id, object_id: id, reason }),
                // A position the relay will not take is no write the person
                // made: this device stops sharing there (a member made a
                // viewer meanwhile), and nothing is reported.
                SyncEvent::Refused { id, .. } if self.user_id.is_some_and(|u| id == ids::location(group_id, u)) => {
                    self.forget_sharing(group_id);
                    changed = true;
                }
                SyncEvent::Refused { id, reason, op } => {
                    let (write, body) = match &op {
                        Op::Create { object_type, plain, .. } => ("create", body_of(*object_type, plain)),
                        Op::Edit { object_type, plain, .. } => ("edit", body_of(*object_type, plain)),
                        Op::Delete { .. } => ("delete", None),
                    };
                    let text = match &op {
                        Op::Create { object_type: ObjectType::NoteUpdate, plain, .. } => self.note_text_with(group_id, plain),
                        _ => None,
                    };
                    report.writes_refused.push(RefusedWrite { group_id, object_id: id, write: write.to_owned(), reason, body, text });
                    changed = true;
                }
                SyncEvent::StartedOver => {
                    report.started_over.push(group_id);
                    changed = true;
                }
                _ => {}
            }
        }
        changed
    }

    /// A note's text with one `note_update` applied on what the device
    /// holds of the note: what a refused session had made of it.
    fn note_text_with(&mut self, group_id: Uuid, plain: &[u8]) -> Option<String> {
        let update = Document::<NoteUpdate>::decode(plain).ok()?;
        let mut doc = self.syncer().open_note(group_id, update.meta.parent_id?).ok()?;
        doc.apply(&update.body.update).ok()?;
        Some(doc.text())
    }

    /// The retention sweep of one group (the scope ledger's "Auto-delete
    /// of old messages"): a holder that may write deletes every message
    /// older than the group profile's `message_retention_months` (12 when
    /// the profile does not say, 0 for never), with the children it holds.
    /// Nothing without a profile the device can read: it cannot know the
    /// setting. Answers how many messages went into the outbox.
    fn sweep_retention(&mut self, group_id: Uuid) -> Result<u32, CoreError> {
        if self.store.group(group_id).is_none_or(|g| g.phase != Phase::Holder) || self.may_write(group_id).is_err() {
            return Ok(0);
        }
        let Some(ObjectBody::GroupProfile(profile)) = self.view(group_id, ids::group_profile(group_id)).map(|v| v.body) else { return Ok(0) };
        let months = profile.retention_months();
        if months == 0 {
            return Ok(0);
        }
        let cutoff = crate::civil::months_before(self.now(), months);
        Ok(self.syncer().sweep_messages(group_id, cutoff)?)
    }

    /// A new note session on everything the device holds of the note now;
    /// answers its id and the note's text.
    fn note_session(&mut self, group_id: Uuid, note_id: Uuid) -> Result<(Uuid, String), CoreError> {
        let updates = self.syncer().note_updates(group_id, note_id).into_iter().collect();
        let text = self.syncer().open_note_on(group_id, note_id, Some(&updates))?.text();
        let session_id = ids::random(&mut self.rng);
        self.note_sessions_opened += 1;
        self.note_sessions.insert(session_id, NoteBase { group_id, note_id, updates, opened: self.note_sessions_opened });
        while self.note_sessions.len() > NOTE_SESSIONS {
            let Some(oldest) = self.note_sessions.iter().min_by_key(|(_, s)| s.opened).map(|(id, _)| *id) else { break };
            self.note_sessions.remove(&oldest);
        }
        Ok((session_id, text))
    }

    /// A device that waits for the group's history waits for a holder to
    /// answer its request, and the relay takes an answer only from a
    /// device whose user may write. When no other device that holds the
    /// group's keys is such a one (the other holders are viewers', or
    /// there is none), nobody will answer: the device stops waiting and
    /// holds the group from what the relay's window had. A device that
    /// could answer and is only away is waited for, as before; a server
    /// that does not say who holds the keys or who the members are
    /// decides nothing.
    async fn go_on_if_unanswerable(&mut self, group_id: Uuid) -> Result<Vec<SyncEvent>, CoreError> {
        if !self.syncer().awaits_history(group_id) {
            return Ok(Vec::new());
        }
        let (Ok(members), Ok(holders)) = (self.connect.list_members(group_id).await, crate::keys::Devices::list_devices(&self.connect, self.device_id, group_id).await) else { return Ok(Vec::new()) };
        let writes = |user: Uuid| members.iter().any(|m| m.user_id == user && m.role != "viewer");
        if holders.iter().any(|d| d.id != self.device_id && writes(d.user_id)) {
            return Ok(Vec::new());
        }
        let mut syncer = Syncer { device_id: self.device_id, store: &mut self.store, keyring: &self.keyring, rng: &mut self.rng };
        Ok(syncer.go_on_without_history(&self.connect, group_id).await?)
    }

    /// Puts a sealed file into the bucket under its key: the presign, then
    /// the bytes. The bucket never replaces a file (`already_exists`,
    /// since 2027-01-01). A key that holds these very bytes is this file,
    /// sent by an upload whose answer never came: there is nothing left to
    /// send, and the file is in. A key that holds anything else is
    /// another file's, and the refusal stands.
    async fn put_blob(&self, group_id: Uuid, key: &str, stored: Vec<u8>) -> Result<(), CoreError> {
        let grant = match self.connect.presign_upload(group_id, key, stored.len() as i64).await {
            Ok(grant) => grant,
            Err(e) if e.code == Code::AlreadyExists => {
                return match self.get_blob(group_id, key).await {
                    Ok(there) if there == stored => Ok(()),
                    Ok(_) => Err(e.into()),
                    // Whether it is this file could not be read: nothing is
                    // decided, and the upload is tried again.
                    Err(unread) => Err(unread),
                };
            }
            Err(e) => return Err(e.into()),
        };
        let response = self
            .connect
            .transport()
            .send(Request { method: "PUT".to_owned(), url: grant.url, headers: vec![Header::new("content-type", "application/octet-stream")], body: stored })
            .await
            .map_err(|e| CoreError::Api { code: "unavailable".into(), detail: e.to_string() })?;
        if !(200..300).contains(&response.status) {
            return Err(CoreError::Api { code: "unavailable".into(), detail: format!("upload: HTTP {}", response.status) });
        }
        Ok(())
    }

    /// A file as the bucket holds it, sealed. `not_found` when the bucket
    /// does not have it (it keeps one for 28 days), `unavailable` when the
    /// bucket or the presign could not be reached.
    async fn get_blob(&self, group_id: Uuid, key: &str) -> Result<Vec<u8>, CoreError> {
        let grant = self.connect.presign_download(group_id, key).await?;
        let response = self
            .connect
            .transport()
            .send(Request { method: "GET".to_owned(), url: grant.url, headers: Vec::new(), body: Vec::new() })
            .await
            .map_err(|e| CoreError::Api { code: "unavailable".into(), detail: e.to_string() })?;
        // The bucket answers 404 for a file that is not there (never
        // uploaded, or expired: `02-storage.md`); anything else is the
        // bucket failing, and says nothing about the file.
        if response.status != 200 {
            let code = if response.status == 404 { "not_found" } else { "unavailable" };
            return Err(CoreError::Api { code: code.into(), detail: format!("download: HTTP {}", response.status) });
        }
        Ok(response.body)
    }

    /// A viewer reads only: its write is refused here, before the outbox,
    /// with the answer the server would give at the push. A role the server
    /// has not told (an older server) refuses nothing.
    fn may_write(&self, group_id: Uuid) -> Result<(), CoreError> {
        match self.roles.get(&group_id).map(String::as_str) {
            Some("viewer") => Err(CoreError::Forbidden { reason: "a viewer reads only".into() }),
            _ => Ok(()),
        }
    }

    /// The schema version an object's row was written in, as its header
    /// says; none without a live row (a create not pushed yet is this
    /// core's own, at its own version).
    fn stored_version(&self, group_id: Uuid, id: Uuid) -> Option<u32> {
        let row = self.store.row(group_id, id).filter(|r| !r.deleted)?;
        Some(crate::envelope::Envelope::peek(row.value.as_ref()?).ok()?.schema_version)
    }

    fn view(&self, group_id: Uuid, id: Uuid) -> Option<ObjectView> {
        let row = self.store.row(group_id, id)?;
        if row.deleted {
            return None;
        }
        let pending = self.store.pending(group_id, id);
        let plain = match pending.map(|p| &p.op) {
            Some(Op::Create { plain, .. } | Op::Edit { plain, .. }) => plain.clone(),
            Some(Op::Delete { .. }) => return None,
            None => {
                let value = row.value.as_ref()?;
                let envelope = crate::envelope::Envelope::decode(value).ok()?;
                self.keyring.open_with(group_id, envelope.header.key_id, |key| envelope.open(key, group_id, id))?.ok()?
            }
        };
        let object_type = row.object_type.or_else(|| {
            let value = row.value.as_ref()?;
            ObjectType::from_number(crate::envelope::Envelope::peek(value).ok()?.object_type)
        })?;
        let fields = crate::wire::decode(&plain).ok()?;
        let meta = Meta::from_fields(&fields).ok()?;
        let body = ObjectBody::from_fields(object_type, &fields)?;
        Some(ObjectView { id, parent_id: meta.parent_id, author: meta.author, authored_at_ms: meta.authored_at, edited_at_ms: meta.edited_at, seq: row.seq, pending: pending.is_some(), body })
    }
}

/// The core.
#[cfg_attr(not(target_arch = "wasm32"), derive(uniffi::Object))]
pub struct Core {
    inner: Mutex<Inner>,
}

#[cfg_attr(not(target_arch = "wasm32"), uniffi::export)]
impl Core {
    /// Opens the core over the shell's seams and the deployment's origin
    /// (`https://<host>`). The device id is minted on first use and kept
    /// in the secrets; a kept session token is sent until it is refused.
    #[cfg_attr(not(target_arch = "wasm32"), uniffi::constructor)]
    pub fn new(transport: Arc<dyn Transport>, storage: Arc<dyn Storage>, secrets: Arc<dyn Secrets>, device_key: Arc<dyn DeviceKey>, random: Arc<dyn Random>, clock: Arc<dyn Clock>, base_url: String) -> Arc<Core> {
        let mut rng = CoreRng::from_shell(&*random);
        let device_id = match secrets.get_secret(SECRET_DEVICE_ID.to_owned()).and_then(|s| s.parse().ok()) {
            Some(id) => id,
            None => {
                let id = ids::random(&mut rng);
                secrets.set_secret(SECRET_DEVICE_ID.to_owned(), id.to_string());
                id
            }
        };
        let connect = Connect::new(transport, &base_url);
        connect.set_session_token(secrets.get_secret(SECRET_SESSION_TOKEN.to_owned()));
        let store = Store::open(Box::new(storage.clone()));
        let mut keyring = Keyring::new();
        let mut pins = crate::trust::Pins::new();
        Inner::load_trust(&*storage, &mut keyring, &mut pins);
        let vouched = Inner::load_vouched(&*storage, &pins);
        let parents = Inner::load_parents(&*storage);
        let joined = Inner::load_joined(&*storage);
        let roles = Inner::load_roles(&*storage);
        let file_requests = Inner::load_file_requests(&*storage);
        let file_queue = Inner::load_file_queue(&*storage);
        let seen = Inner::load_seen(&*storage);
        let sharing = Inner::load_sharing(&*storage);
        let mut inner = Inner { device_id, user_id: None, device_key, clock, secrets, storage, store, keyring, pins, rng, connect, roles, parents, joined, vouched, seen, gone: std::collections::BTreeMap::new(), note_sessions: std::collections::BTreeMap::new(), note_sessions_opened: 0, file_requests, file_queue, sharing };
        // A group held before this device kept markers starts with all of
        // it seen.
        for group_id in inner.store.groups() {
            inner.settle_seen(group_id);
        }
        Arc::new(Core { inner: Mutex::new(inner) })
    }

    /// This device's id.
    pub async fn device_id(&self) -> Uuid {
        self.inner.lock().await.device_id
    }

    /// This device's fingerprint, what the approver reads off its screen.
    pub async fn fingerprint(&self) -> String {
        fingerprint(&self.inner.lock().await.device_key.public_key())
    }

    /// The signed-in user, once known.
    pub async fn user_id(&self) -> Option<Uuid> {
        self.inner.lock().await.user_id
    }

    // ---- Signing in ----

    /// A browser session's cookie carries the session instead of a token:
    /// the web shell passes none.
    pub async fn set_session_token(&self, token: Option<String>) {
        let inner = self.inner.lock().await;
        // Another session, or none: whoever the last one signed in as is
        // not who this one does.
        if inner.secrets.get_secret(SECRET_SESSION_TOKEN.to_owned()) != token {
            inner.forget_identity();
        }
        match &token {
            Some(t) => inner.secrets.set_secret(SECRET_SESSION_TOKEN.to_owned(), t.clone()),
            None => inner.secrets.delete_secret(SECRET_SESSION_TOKEN.to_owned()),
        }
        inner.connect.set_session_token(token);
    }

    /// Who the kept session signs in as, if it still does.
    pub async fn restore_session(&self) -> Result<Option<Identity>, CoreError> {
        let mut inner = self.inner.lock().await;
        let Some(token) = inner.secrets.get_secret(SECRET_SESSION_TOKEN.to_owned()) else { return Ok(None) };
        let kratos = Kratos::new(inner.connect.transport(), inner.connect.base_url());
        match kratos.whoami(&token).await {
            Ok(identity) => {
                inner.user_id = identity.id.parse().ok();
                inner.remember_identity(&identity);
                Ok(Some(identity))
            }
            Err(KratosError::Unauthenticated) => {
                inner.secrets.delete_secret(SECRET_SESSION_TOKEN.to_owned());
                inner.forget_identity();
                inner.connect.set_session_token(None);
                inner.user_id = None;
                Ok(None)
            }
            Err(e) => Err(e.into()),
        }
    }

    /// Starts a native sign-in that returns to `return_to`.
    pub async fn start_login(&self, return_to: String) -> Result<LoginStart, CoreError> {
        let inner = self.inner.lock().await;
        let kratos = Kratos::new(inner.connect.transport(), inner.connect.base_url());
        Ok(kratos.start_login(&return_to).await?)
    }

    /// The browser came back with `code`: the session is kept and the
    /// identity known.
    pub async fn finish_login(&self, start: LoginStart, code: String) -> Result<Identity, CoreError> {
        let mut inner = self.inner.lock().await;
        let kratos = Kratos::new(inner.connect.transport(), inner.connect.base_url());
        let token = kratos.finish_login(&start, &code).await?;
        let identity = kratos.whoami(&token).await?;
        inner.secrets.set_secret(SECRET_SESSION_TOKEN.to_owned(), token.clone());
        inner.remember_identity(&identity);
        inner.connect.set_session_token(Some(token));
        inner.user_id = identity.id.parse().ok();
        Ok(identity)
    }

    /// Ends the session.
    pub async fn logout(&self) -> Result<(), CoreError> {
        let mut inner = self.inner.lock().await;
        if let Some(token) = inner.secrets.get_secret(SECRET_SESSION_TOKEN.to_owned()) {
            let kratos = Kratos::new(inner.connect.transport(), inner.connect.base_url());
            let _ = kratos.logout(&token).await;
        }
        // A share never outlives the session it was started in: the device
        // forgets every share, and each position it wrote is deleted as
        // Stop deletes it, its tombstone waiting in the outbox for this
        // person's next sync. A tombstone that cannot be queued does not
        // keep anyone signed in: the share is forgotten all the same, and
        // the other devices' sweep takes the position down an hour past
        // its end (L5).
        let shared: Vec<Uuid> = inner.sharing.keys().copied().collect();
        for group_id in shared {
            let _ = inner.end_sharing(group_id);
        }
        inner.forget_identity();
        inner.secrets.delete_secret(SECRET_SESSION_TOKEN.to_owned());
        inner.connect.set_session_token(None);
        inner.user_id = None;
        Ok(())
    }

    /// Registers this device with its public key (`ios`, `android` or
    /// `web`). A repeat refreshes.
    pub async fn register_device(&self, platform: String) -> Result<(), CoreError> {
        let mut inner = self.inner.lock().await;
        let inner = &mut *inner;
        let mut kx = KeyExchange { device_id: inner.device_id, device_key: &*inner.device_key, keyring: &mut inner.keyring, pins: &mut inner.pins, rng: &mut inner.rng };
        Ok(kx.register(&inner.connect, &platform).await?)
    }

    /// Hands the server the push token (`apns` or `fcm`); empty clears.
    pub async fn set_push_token(&self, provider: String, token: String) -> Result<(), CoreError> {
        let inner = self.inner.lock().await;
        Ok(inner.connect.set_push_token(inner.device_id, &provider, &token).await?)
    }

    // ---- Groups ----

    /// The groups the user is in, with whether this device can read them.
    pub async fn list_groups(&self) -> Result<Vec<GroupView>, CoreError> {
        let mut inner = self.inner.lock().await;
        let groups = inner.connect.list_groups().await?;
        inner.remember_roles(&groups);
        Ok(groups.into_iter().map(|g| inner.group_view(g.id, g.parent_group_id, g.role)).collect())
    }

    /// A new group, or a subgroup: created on the server, its first key
    /// minted here. The profile is the shell's first object in it.
    pub async fn create_group(&self, parent_group_id: Option<Uuid>) -> Result<Uuid, CoreError> {
        let mut inner = self.inner.lock().await;
        let inner = &mut *inner;
        let group = inner.connect.create_group(parent_group_id).await?;
        let me: Vec<Uuid> = inner.user_id.into_iter().collect();
        let mut kx = KeyExchange { device_id: inner.device_id, device_key: &*inner.device_key, keyring: &mut inner.keyring, pins: &mut inner.pins, rng: &mut inner.rng };
        kx.create_group_key(&inner.connect, group.id, &me).await?;
        inner.persist_trust(Some(group.id));
        inner.store.ensure(group.id);
        inner.set_role(group.id, "admin");
        // The parent is the one this device asked for, not the one the
        // answer names.
        if let Some(parent) = parent_group_id {
            inner.remember_parent(group.id, parent);
        }
        Ok(group.id)
    }

    /// The group's members.
    pub async fn list_members(&self, group_id: Uuid) -> Result<Vec<Membership>, CoreError> {
        let inner = self.inner.lock().await;
        let members = inner.connect.list_members(group_id).await?;
        inner.remember_members(group_id, &members);
        Ok(members)
    }

    /// Removes a member; the holders rotate at their next sync.
    pub async fn remove_member(&self, group_id: Uuid, user_id: Uuid) -> Result<(), CoreError> {
        self.inner.lock().await.connect.remove_member(group_id, user_id).await?;
        Ok(())
    }

    /// Changes a member's role.
    pub async fn set_member_role(&self, group_id: Uuid, user_id: Uuid, role: String) -> Result<(), CoreError> {
        self.inner.lock().await.connect.set_member_role(group_id, user_id, &role).await?;
        Ok(())
    }

    /// Leaves a group and forgets it.
    pub async fn leave_group(&self, group_id: Uuid) -> Result<(), CoreError> {
        let mut inner = self.inner.lock().await;
        inner.connect.leave_group(group_id).await?;
        inner.forget_group(group_id);
        Ok(())
    }

    /// Drops what this device holds of a group that is not the user's any
    /// more (`SyncReport.groups_gone`): its rows, its outbox, its keys.
    /// Only this device: nothing is asked of the server. `Forbidden` for a
    /// group the last sync did not find gone; a group one is in is left
    /// with `leave_group`.
    pub async fn forget_group(&self, group_id: Uuid) -> Result<(), CoreError> {
        let mut inner = self.inner.lock().await;
        if inner.gone.remove(&group_id).is_none() {
            return Err(CoreError::Forbidden { reason: "the group is still the user's: leave it instead".into() });
        }
        inner.forget_group(group_id);
        Ok(())
    }

    /// Adds a member of the parent group to a subgroup, as `member` or
    /// `viewer`, without an invite (`02-group.md`): the caller is an admin
    /// or member of the subgroup. Subgroup trust is parent trust
    /// (`02-device.md`): the new member's devices that hold the parent's
    /// key get the subgroup's key at once, published by this device and
    /// sealed under the parent's key, when the subgroup has one key
    /// generation and this device minted it (the device that made the
    /// subgroup, before any rotation). A device the server lists for that
    /// user and that holds no key of the parent opens nothing. Otherwise
    /// the devices ask at their next sync, and a holder's person approves
    /// them like any other request (a tap is enough: the keys go out
    /// under the parent's key). The membership is the answer either way:
    /// a hand-over that fails here is left to that second path.
    pub async fn add_member(&self, group_id: Uuid, user_id: Uuid, role: String) -> Result<Membership, CoreError> {
        let mut inner = self.inner.lock().await;
        let membership = inner.connect.add_member(group_id, user_id, &role).await?;
        let inner = &mut *inner;
        if let Some(grant) = inner.parent_grant(group_id)
            && let Grant::Parent(parent, ..) = &grant
            && let Ok(holders) = crate::keys::Devices::list_devices(&inner.connect, inner.device_id, *parent).await
        {
            let theirs: Vec<crate::keys::DeviceInfo> = holders.into_iter().filter(|d| d.user_id == user_id).collect();
            let mut roster = inner.holders_of_latest(group_id);
            roster.push(user_id);
            let mut kx = KeyExchange { device_id: inner.device_id, device_key: &*inner.device_key, keyring: &mut inner.keyring, pins: &mut inner.pins, rng: &mut inner.rng };
            if kx.publish_to(&inner.connect, group_id, &theirs, grant.shared(), &roster).await.is_ok_and(|landed| !landed.is_empty()) {
                inner.persist_trust(Some(group_id));
            }
        }
        Ok(membership)
    }

    /// Deletes a group and its subgroups for everyone, an admin's call:
    /// the server stops answering any membership of them and purges their
    /// rows, files and keys. This device forgets them at once; another is
    /// told at its next sync (`SyncReport.groups_gone`) and keeps what it
    /// holds until its user drops it (`forget_group`).
    pub async fn delete_group(&self, group_id: Uuid) -> Result<(), CoreError> {
        let mut inner = self.inner.lock().await;
        // The subgroups as the server has them now, so each is forgotten.
        let groups = inner.connect.list_groups().await?;
        inner.remember_roles(&groups);
        inner.connect.delete_group(group_id).await?;
        for group_id in inner.subtree(group_id) {
            inner.forget_group(group_id);
        }
        Ok(())
    }

    /// The devices that hold a key of the group, with their fingerprints:
    /// the caller's own and the other members'. The calling device must
    /// hold one itself.
    pub async fn list_devices(&self, group_id: Uuid) -> Result<Vec<DeviceView>, CoreError> {
        let inner = self.inner.lock().await;
        let devices = crate::keys::Devices::list_devices(&inner.connect, inner.device_id, group_id).await?;
        Ok(devices
            .into_iter()
            .map(|d| DeviceView {
                device_id: d.id,
                user_id: d.user_id,
                platform: d.platform,
                fingerprint: <[u8; 32]>::try_from(d.public_key.as_slice()).map(|pk| fingerprint(&pk)).unwrap_or_default(),
                this_device: d.id == inner.device_id,
            })
            .collect())
    }

    /// Removes one of the signed-in user's devices from the server: its
    /// wrapped keys and key requests go with it. Answers the groups this
    /// device holds in which the removed one held a key. Their keys are
    /// rotated by the next holder to sync, this device's own next sync
    /// included (a device that is gone still has every key it held, and
    /// it may be one that was lost); `rotate_keys` does it at once.
    /// Removing this very device (what a browser that is not remembered
    /// does before it signs out) makes it forget every group and key it
    /// held, so it starts as a new device if it registers again; the
    /// answer is empty then.
    pub async fn remove_device(&self, device_id: Uuid) -> Result<Vec<Uuid>, CoreError> {
        let mut inner = self.inner.lock().await;
        let myself = device_id == inner.device_id;
        let mut held = Vec::new();
        if !myself {
            for group_id in inner.keyring.groups() {
                // A group this device cannot list (it left, it was removed)
                // is not one it could rotate either.
                if let Ok(devices) = crate::keys::Devices::list_devices(&inner.connect, inner.device_id, group_id).await
                    && devices.iter().any(|d| d.id == device_id)
                {
                    held.push(group_id);
                }
            }
        }
        inner.connect.remove_device(device_id).await?;
        if myself {
            inner.forget_every_group();
            // A device that registers again is a new one: it shows another
            // pairing code.
            inner.secrets.delete_secret(SECRET_PAIRING.to_owned());
        }
        Ok(held)
    }

    /// Deletes the signed-in user's account, for good: the server takes
    /// them out of every group (a group they were alone in is deleted, one
    /// they were the only admin of gets another), removes their devices
    /// and deletes the identity. Answers the id of the purge that does it.
    /// This device forgets every group and key at once and is signed out;
    /// export first what should be kept.
    pub async fn delete_account(&self) -> Result<String, CoreError> {
        let mut inner = self.inner.lock().await;
        let purge_id = inner.connect.delete_account().await?;
        inner.forget_every_group();
        inner.secrets.delete_secret(SECRET_PAIRING.to_owned());
        inner.forget_identity();
        inner.secrets.delete_secret(SECRET_SESSION_TOKEN.to_owned());
        inner.connect.set_session_token(None);
        inner.user_id = None;
        Ok(purge_id)
    }

    /// An invite link (`/join/<code>#<secret>`, to be prefixed with the
    /// origin): the invite on the server, its secret in the group's
    /// objects for every holder to verify joiners with.
    pub async fn create_invite(&self, group_id: Uuid, role: String, expires_at_ms: i64, max_uses: i32) -> Result<String, CoreError> {
        let mut inner = self.inner.lock().await;
        let user = inner.user()?;
        let invite = inner.connect.create_invite(group_id, &role, expires_at_ms, max_uses).await?;
        let secret = crate::invite::InviteSecret::mint(&mut inner.rng);
        let now = inner.now();
        let doc = Document::new(user, now, InviteSecret { invite_id: invite.id, secret: secret.bytes().to_vec() });
        let id = ids::random(&mut inner.rng);
        inner.syncer().create(group_id, id, ObjectType::InviteSecret, doc.encode())?;
        Ok(join_link(&invite.code, &secret))
    }

    /// Joins through a link: accepts the invite and asks the holders for
    /// the keys with the invite's tag; a holder approves at its next look.
    /// The link's secret is kept until the keys are here: it is what the
    /// approving device seals them under, so this device takes its first
    /// key only from someone the link reached. A member opens a link of a
    /// group they are in already to bring another of their devices into
    /// it: nothing changes on the server, and the request carries the tag.
    pub async fn join(&self, link: String) -> Result<JoinResult, CoreError> {
        let mut inner = self.inner.lock().await;
        let (code, secret) = parse_join_link(&link).ok_or(CoreError::Link)?;
        let (membership, invite) = inner.connect.accept_invite(&code).await?;
        inner.store.ensure(membership.group_id);
        inner.set_role(membership.group_id, &membership.role);
        let inner = &mut *inner;
        // Kept before the request is made, so that an answer lost on the
        // way leaves no request standing whose keys this device could not
        // open; a request the server refused needs none.
        inner.remember_joined(membership.group_id, invite.id, secret.clone());
        let mut kx = KeyExchange { device_id: inner.device_id, device_key: &*inner.device_key, keyring: &mut inner.keyring, pins: &mut inner.pins, rng: &mut inner.rng };
        let request = match kx.request_keys(&inner.connect, membership.group_id, Some((invite.id, &secret))).await {
            Ok(request) => request,
            Err(e) => {
                if !matches!(&e, KeyError::Api(api) if offline::unanswered(api)) {
                    inner.forget_joined(membership.group_id);
                }
                return Err(e.into());
            }
        };
        Ok(JoinResult { group_id: membership.group_id, request_id: request.id })
    }

    /// The key requests this device may approve. Every one waits for a
    /// person: nothing is handed over on the server's word that a device
    /// holds another group's key. `needs_pairing` says which a tap cannot
    /// approve.
    pub async fn pending_key_requests(&self) -> Result<Vec<PendingRequestView>, CoreError> {
        let inner = self.inner.lock().await;
        let requests = crate::keys::Devices::list_key_requests(&inner.connect, inner.device_id).await?;
        let secrets = inner.invite_secrets();
        let pending = crate::keys::pending_requests_of(inner.device_id, requests, |invite_id| secrets.iter().find(|(id, _)| *id == invite_id).map(|(_, s)| s.clone()));
        Ok(pending.into_iter().map(|p| inner.pending_view(p, &secrets)).collect())
    }

    /// Approves a request as the screen showed it: `device_id`,
    /// `fingerprint` and `invite_verified` are the `PendingRequestView`'s,
    /// handed back. The request is read again, and the keys are wrapped
    /// only when it still names that device with that key and the invite
    /// still vouches (or does not) as shown; otherwise
    /// [`ApprovalError::Changed`], and nothing is wrapped. The keys go out
    /// sealed under what the two devices share: the invite's secret, or
    /// for a subgroup the parent's key. A request that has neither
    /// (`needs_pairing`) is [`ApprovalError::NeedsPairing`]: that device
    /// is approved by its pairing code.
    pub async fn approve_key_request(&self, request_id: Uuid, device_id: Uuid, fingerprint: String, invite_verified: Option<bool>) -> Result<(), ApprovalError> {
        let mut inner = self.inner.lock().await;
        let inner = &mut *inner;
        let requests = crate::keys::Devices::list_key_requests(&inner.connect, inner.device_id).await.map_err(CoreError::from)?;
        let secrets = inner.invite_secrets();
        let pending = crate::keys::pending_requests_of(inner.device_id, requests, |invite_id| secrets.iter().find(|(id, _)| *id == invite_id).map(|(_, s)| s.clone()));
        let p = pending.into_iter().find(|p| p.request.id == request_id).ok_or(ApprovalError::Gone)?;
        if p.request.device.id != device_id || p.fingerprint != fingerprint || p.invite_verified != invite_verified {
            return Err(ApprovalError::Changed { device_id, shown: fingerprint, offered: p.fingerprint });
        }
        let grant = inner.grant_for(&p, &secrets).ok_or(ApprovalError::NeedsPairing { device_id })?;
        let roster = inner.holders_of_latest(p.request.group_id);
        let mut kx = KeyExchange { device_id: inner.device_id, device_key: &*inner.device_key, keyring: &mut inner.keyring, pins: &mut inner.pins, rng: &mut inner.rng };
        kx.approve(&inner.connect, &p.request, grant.shared(), &roster).await.map_err(CoreError::from)?;
        inner.persist_trust(Some(p.request.group_id));
        Ok(())
    }

    /// Mints the next key generation for the group (after a removal). An
    /// error when it could not be published and no other device's was
    /// adopted: the group is then still on the key it was on.
    pub async fn rotate_keys(&self, group_id: Uuid) -> Result<(), CoreError> {
        let mut inner = self.inner.lock().await;
        let inner = &mut *inner;
        // Who the new generation is for: the members now, or, when the
        // server does not say, whoever held the last one (a sync then finds
        // who of them is gone).
        let users: std::collections::BTreeSet<Uuid> = match inner.connect.list_members(group_id).await {
            Ok(members) => {
                inner.remember_members(group_id, &members);
                members.iter().map(|m| m.user_id).collect()
            }
            Err(_) => inner.holders_of_latest(group_id).into_iter().collect(),
        };
        let devices = crate::keys::Devices::list_devices(&inner.connect, inner.device_id, group_id).await.map(|devices| devices.into_iter().map(|d| d.id).collect()).unwrap_or_default();
        inner.rotate(group_id, &rotation::Holders { users, devices }).await?;
        Ok(())
    }

    // ---- Sync ----

    /// The `history_ready` wake-up, with the `request_id`, `through_seq`
    /// and `complete` of its payload: a holder pushed history for this
    /// device's request. Call `sync` after it. A wake-up that never arrives
    /// costs only the wait for the next sync, which reads the request
    /// itself.
    pub async fn history_ready(&self, request_id: Uuid, through_seq: i64, complete: bool) {
        self.inner.lock().await.syncer().history_ready(request_id, through_seq, complete);
    }

    /// One sync of everything: keys received, every held group pulled,
    /// acked and pushed, history served, keys asked for where the user is
    /// a member and the device holds none.
    pub async fn sync(&self) -> Result<SyncReport, CoreError> {
        let mut inner = self.inner.lock().await;
        let inner = &mut *inner;
        let mut report = SyncReport::default();
        let groups = inner.connect.list_groups().await?;
        inner.remember_roles(&groups);
        let wraps = crate::keys::Devices::get_wrapped_keys(&inner.connect, inner.device_id, None).await?;
        // The groups the server holds a key of for this device. A device
        // that kept the keys of a group its user was taken out of and put
        // back into holds some locally and none there: it asks again, like
        // a device that holds none, or it would never get a later
        // generation.
        let wrapped: std::collections::BTreeSet<Uuid> = wraps.iter().map(|k| k.group_id).collect();
        let held = inner.held();
        let mut kx = KeyExchange { device_id: inner.device_id, device_key: &*inner.device_key, keyring: &mut inner.keyring, pins: &mut inner.pins, rng: &mut inner.rng };
        let events = kx.take(wraps, &held);
        for event in &events {
            match event {
                KeyEvent::Received { group_id, .. } | KeyEvent::Replaced { group_id, .. } => {
                    if !report.keys_received.contains(group_id) {
                        report.keys_received.push(*group_id);
                    }
                }
                KeyEvent::Pin(PinMismatch { device_id, pinned, offered }) => report.pin_alerts.push(PinAlert { device_id: *device_id, pinned: fingerprint(pinned), offered: fingerprint(offered) }),
                _ => {}
            }
        }
        inner.persist_trust(None);
        // What each wrap said about who has held its key, for the rotation
        // below; and an invite's secret has done its work once the keys it
        // vouched for are here.
        inner.heard_generations(&events);
        inner.settle_joined(&report.keys_received);
        let listed: Vec<Uuid> = groups.iter().map(|g| g.id).collect();
        for g in groups {
            if !inner.keyring.holds(g.id) && wrapped.contains(&g.id) {
                // Its keys are on the server and this device has opened
                // none: each is sealed under something that is not here
                // yet (a subgroup's, under a parent's key this device still
                // waits for) or was made by nobody it shares a secret
                // with. Asking again would be refused, since the server
                // counts the device a holder; it waits, and says so.
                report.fail(g.id, "keys", CoreError::NoKey { group_id: g.id });
                continue;
            }
            if !inner.keyring.holds(g.id) || !wrapped.contains(&g.id) {
                let mut kx = KeyExchange { device_id: inner.device_id, device_key: &*inner.device_key, keyring: &mut inner.keyring, pins: &mut inner.pins, rng: &mut inner.rng };
                if let Err(e) = kx.request_keys(&inner.connect, g.id, None).await {
                    report.fail(g.id, "keys", e);
                }
                continue;
            }
            inner.store.ensure(g.id);
            // Before anything is sealed for the group in this sync: the
            // next key generation, when a member is gone since the last.
            match inner.rotate_if_due(g.id).await {
                Ok(true) => report.keys_rotated.push(g.id),
                Ok(false) => {}
                Err(e) => report.fail(g.id, "rotation", e),
            }
            // This device's sharing of its position, once its end has come,
            // ends before the log, so the tombstone goes in this sync.
            match inner.end_sharing_if_due(g.id) {
                Ok(true) => report.sharing_ended.push(g.id),
                Ok(false) => {}
                Err(e) => report.fail(g.id, "location", e),
            }
            // The files that wait for the bucket go before the log, so a
            // write is pushed once the file it names can be fetched; a
            // file the storage service will never take refuses its write.
            let mut changed = false;
            let (uploaded, failures, refused) = inner.upload_queued(g.id).await;
            report.files_uploaded += uploaded;
            for (object_id, e) in failures {
                report.fail(g.id, &format!("file of {object_id}"), e);
            }
            if !refused.is_empty() {
                let mut events = Vec::new();
                for (object_id, reason) in refused {
                    inner.syncer().refuse(g.id, object_id, &reason, &mut events);
                }
                changed |= inner.fold_events(g.id, events, &mut report);
            }
            // The group's sync, and once more when the sweeps that follow it
            // (messages past the group's retention, positions an hour past
            // their end) found something to delete, so it goes in this sync.
            for pass in 0..2 {
                let mut syncer = Syncer { device_id: inner.device_id, store: &mut inner.store, keyring: &inner.keyring, rng: &mut inner.rng };
                match syncer.sync_group(&inner.connect, g.id).await {
                    Ok(events) => changed |= inner.fold_events(g.id, events, &mut report),
                    Err(e) => {
                        report.fail(g.id, "", e);
                        break;
                    }
                }
                if pass > 0 {
                    break;
                }
                let mut swept = false;
                match inner.sweep_retention(g.id) {
                    Ok(0) => {}
                    Ok(messages) => {
                        report.retention_swept.push(RetentionSweep { group_id: g.id, messages });
                        swept = true;
                    }
                    Err(e) => report.fail(g.id, "retention", e),
                }
                match inner.sweep_positions(g.id) {
                    Ok(0) => {}
                    Ok(_) => swept = true,
                    Err(e) => report.fail(g.id, "location", e),
                }
                if !swept {
                    break;
                }
                changed = true;
            }
            // A history request that only viewers' devices could answer is
            // answered by nobody: the device goes on with what the window
            // had, and its writes go at the next sync.
            match inner.go_on_if_unanswerable(g.id).await {
                Ok(events) => changed |= inner.fold_events(g.id, events, &mut report),
                Err(e) => report.fail(g.id, "history", e),
            }
            inner.settle_seen(g.id);
            if changed {
                report.changed.push(g.id);
            }
            // Serving history puts rows into the log, which the relay takes
            // only from a role that writes: a viewer's device claims
            // nothing, is told of no file to put back, and leaves every
            // request to a holder that may answer it.
            if inner.may_write(g.id).is_ok() {
                let mut syncer = Syncer { device_id: inner.device_id, store: &mut inner.store, keyring: &inner.keyring, rng: &mut inner.rng };
                match syncer.serve_history(&inner.connect, g.id).await {
                    Ok(events) => {
                        report.history_served += events.iter().filter(|e| matches!(e, SyncEvent::HistoryServed { .. })).count() as u32;
                        let wanted: Vec<Uuid> = events.iter().filter_map(|e| if let SyncEvent::FileWanted { object_id, .. } = e { Some(*object_id) } else { None }).collect();
                        report.files_wanted.extend(inner.wanted_files(g.id, &wanted));
                    }
                    Err(e) => report.fail(g.id, "history", e),
                }
            }
            inner.follow_file_requests(g.id, &mut report.files_answered).await;
        }
        // What the device holds of a group that is not the user's any more
        // is told, never dropped on the server's word: the server says
        // `not_found` for a group an admin deleted (`02-group.md`,
        // `group_purge`) and `permission_denied` for one the user left or
        // was removed from.
        let mut held = inner.store.groups();
        held.extend(inner.keyring.groups());
        held.sort();
        held.dedup();
        for group_id in held {
            if listed.contains(&group_id) {
                inner.gone.remove(&group_id);
                continue;
            }
            if inner.gone.contains_key(&group_id) {
                continue;
            }
            let deleted = match inner.connect.get_group(group_id).await {
                Err(e) if e.code == Code::NotFound => true,
                Err(e) if e.code == Code::PermissionDenied => false,
                _ => continue,
            };
            inner.gone.insert(group_id, deleted);
            report.groups_gone.push(GoneGroup { group_id, deleted });
        }
        Ok(report)
    }

    // ---- Objects ----

    /// Every live object of a group this device can read.
    pub async fn list_objects(&self, group_id: Uuid) -> Vec<ObjectView> {
        self.inner.lock().await.views(group_id)
    }

    /// The live objects of a group this device can read, of the types
    /// named and under the parent named: what one section of a group's
    /// screen shows, without opening the rest of the group (the rows are
    /// picked by the type and parent the store keeps beside each, and only
    /// those are opened). `object_types` are the types' names as
    /// `ObjectBody` has them (`Post`, `TodoItem`); none named is every
    /// type. `parent_id` keeps the children of that object (an album's
    /// photos, a list's items); without one, objects under any parent and
    /// under none. In id order, like `list_objects`. `Invalid` for a name
    /// that is no type.
    pub async fn list_objects_of(&self, group_id: Uuid, object_types: Vec<String>, parent_id: Option<Uuid>) -> Result<Vec<ObjectView>, CoreError> {
        let mut types = Vec::with_capacity(object_types.len());
        for name in &object_types {
            types.push(*ObjectType::ALL.iter().find(|t| format!("{t:?}") == *name).ok_or_else(|| CoreError::Invalid { reason: format!("no object type is called {name:?}") })?);
        }
        let inner = self.inner.lock().await;
        let Some(group) = inner.store.group(group_id) else { return Ok(Vec::new()) };
        Ok(group
            .rows
            .iter()
            .filter(|(_, row)| !row.deleted && (types.is_empty() || row.object_type.is_some_and(|t| types.contains(&t))) && (parent_id.is_none() || row.parent_id == parent_id))
            .filter_map(|(id, _)| inner.view(group_id, *id))
            .collect())
    }

    /// One object, if held and readable.
    pub async fn read_object(&self, group_id: Uuid, id: Uuid) -> Option<ObjectView> {
        self.inner.lock().await.view(group_id, id)
    }

    /// A new object by the signed-in user, pushed at the next sync. A
    /// per-user singleton (a reaction, a vote) and a group singleton (the
    /// profile) get their derived id.
    pub async fn create_object(&self, group_id: Uuid, parent_id: Option<Uuid>, body: ObjectBody) -> Result<Uuid, CoreError> {
        let mut inner = self.inner.lock().await;
        let user = inner.user()?;
        inner.may_write(group_id)?;
        let object_type = body.object_type();
        let id = match (object_type, parent_id) {
            (ObjectType::GroupProfile, _) => ids::group_profile(group_id),
            (ObjectType::MemberProfile, _) => ids::member_profile(group_id, user),
            (ObjectType::Reaction, Some(parent)) => ids::reaction(parent, user),
            (ObjectType::Vote, Some(parent)) => ids::vote(parent, user),
            _ => ids::random(&mut inner.rng),
        };
        // A singleton that exists is edited, not replaced: a second reaction
        // by the same user changes the first.
        if inner.view(group_id, id).is_some() {
            Self::edit_in(&mut inner, group_id, id, body)?;
        } else {
            self.create_with_id(&mut inner, group_id, id, parent_id, body)?;
        }
        Ok(id)
    }

    /// A new object with a chosen id (the general expense pool,
    /// `general_pool_id`); one that exists is edited.
    pub async fn create_object_with_id(&self, group_id: Uuid, id: Uuid, parent_id: Option<Uuid>, body: ObjectBody) -> Result<(), CoreError> {
        let mut inner = self.inner.lock().await;
        inner.may_write(group_id)?;
        if inner.view(group_id, id).is_some() {
            return Self::edit_in(&mut inner, group_id, id, body);
        }
        self.create_with_id(&mut inner, group_id, id, parent_id, body)
    }

    /// Replaces an object's body; the common fields stay, the edit time
    /// moves. Refused (`Forbidden`) for a viewer, for an append-only type,
    /// and for another member's post, comment, message or per-user
    /// singleton (`06-object-types.md`, the strategy table).
    pub async fn edit_object(&self, group_id: Uuid, id: Uuid, body: ObjectBody) -> Result<(), CoreError> {
        let mut inner = self.inner.lock().await;
        Self::edit_in(&mut inner, group_id, id, body)
    }

    /// Deletes an object and the children this device holds. Refused for a
    /// viewer; any member may delete (moderation is the group's), but a
    /// position only its member: deleting one's own stops sharing it
    /// (`stop_sharing`), another member's is `Forbidden`.
    pub async fn delete_object(&self, group_id: Uuid, id: Uuid) -> Result<(), CoreError> {
        let mut inner = self.inner.lock().await;
        inner.may_write(group_id)?;
        if inner.is_position(group_id, id) {
            let user = inner.user()?;
            if id != ids::location(group_id, user) {
                return Err(CoreError::Forbidden { reason: "only its member takes a position down".into() });
            }
            inner.end_sharing(group_id)?;
            return Ok(());
        }
        Ok(inner.syncer().delete(group_id, id)?)
    }

    /// The group profile's id.
    pub fn group_profile_id(&self, group_id: Uuid) -> Uuid {
        ids::group_profile(group_id)
    }

    /// A member profile's id.
    pub fn member_profile_id(&self, group_id: Uuid, user_id: Uuid) -> Uuid {
        ids::member_profile(group_id, user_id)
    }

    /// The general expense pool's id.
    pub fn general_pool_id(&self, group_id: Uuid) -> Uuid {
        ids::general_pool(group_id)
    }

    /// Makes sure the group's general expense pool exists and answers its
    /// id: written here, once, with the title every shell gives it
    /// (`GENERAL_POOL_TITLE`, `07-shells.md`, "What every shell writes the
    /// same"), when this device holds none; a pool that is there is left
    /// as it is, whatever it has been renamed to. What a shell calls
    /// before it writes an expense into the general pool. Creating it is
    /// a write: `Forbidden` for a viewer when there is none yet.
    pub async fn ensure_general_pool(&self, group_id: Uuid) -> Result<Uuid, CoreError> {
        let mut inner = self.inner.lock().await;
        let id = ids::general_pool(group_id);
        if inner.view(group_id, id).is_none() {
            inner.may_write(group_id)?;
            self.create_with_id(&mut inner, group_id, id, None, ObjectBody::ExpensePool(ExpensePool { title: GENERAL_POOL_TITLE.to_owned(), archived: false }))?;
        }
        Ok(id)
    }

    // ---- Notes ----

    /// A note's body: its `note_update` children combined.
    pub async fn read_note(&self, group_id: Uuid, note_id: Uuid) -> Result<String, CoreError> {
        Ok(self.inner.lock().await.syncer().open_note(group_id, note_id)?.text())
    }

    /// Ends an editing session with the whole text: one `note_update`
    /// child when something changed. Returns whether one was written.
    /// Refused for a viewer, like every write.
    pub async fn save_note(&self, group_id: Uuid, note_id: Uuid, text: String) -> Result<bool, CoreError> {
        let mut inner = self.inner.lock().await;
        let user = inner.user()?;
        inner.may_write(group_id)?;
        let now = inner.now();
        let mut doc = inner.syncer().open_note(group_id, note_id)?;
        doc.set_text(&text);
        Ok(inner.syncer().save_note_session(group_id, note_id, &mut doc, user, now)?.is_some())
    }

    /// Opens a note for an editor that may stay open across syncs: the
    /// text as the device holds it now, and a session that remembers what
    /// that text stands on. `save_note` diffs the editor's text against
    /// the note as it is when it is called, so text typed while a sync
    /// pulled someone else's change would delete that change; a session's
    /// save diffs against what the editor started from, and the two merge.
    /// `Unknown` for a note the device does not hold. Close it with
    /// `close_note_session`; the core keeps the newest `NOTE_SESSIONS`.
    pub async fn open_note(&self, group_id: Uuid, note_id: Uuid) -> Result<NoteSession, CoreError> {
        let mut inner = self.inner.lock().await;
        if !matches!(inner.view(group_id, note_id).map(|v| v.body), Some(ObjectBody::Note(_))) {
            return Err(CoreError::Unknown { id: note_id });
        }
        let (session_id, text) = inner.note_session(group_id, note_id)?;
        Ok(NoteSession { session_id, text, saved: false, merged: false })
    }

    /// Saves what an editor holds as an update against what its session
    /// stands on, never against what a sync brought since: one
    /// `note_update` child when `text` differs from the session's own.
    /// Answers the note as it is now, with everyone's changes merged in,
    /// as a session of its own to continue from: show its `text` (it
    /// differs from the text handed in when `merged`) and hand its
    /// `session_id` to the next save. The session handed in stays good,
    /// now standing on what it just saved: an editor whose person typed
    /// on while the call ran keeps it, saves again, and closes the one
    /// answered. Refused for a viewer; `Invalid` for a session the core
    /// does not hold (closed, or older than the newest `NOTE_SESSIONS`):
    /// open the note again; `Unknown` when the note is gone.
    pub async fn save_note_session(&self, session_id: Uuid, text: String) -> Result<NoteSession, CoreError> {
        let mut inner = self.inner.lock().await;
        let user = inner.user()?;
        let Some(base) = inner.note_sessions.get(&session_id) else { return Err(CoreError::Invalid { reason: "no such note session: open the note again".into() }) };
        let (group_id, note_id, updates) = (base.group_id, base.note_id, base.updates.clone());
        inner.may_write(group_id)?;
        if !matches!(inner.view(group_id, note_id).map(|v| v.body), Some(ObjectBody::Note(_))) {
            return Err(CoreError::Unknown { id: note_id });
        }
        let now = inner.now();
        let mut doc = inner.syncer().open_note_on(group_id, note_id, Some(&updates))?;
        doc.set_text(&text);
        let written = inner.syncer().save_note_session(group_id, note_id, &mut doc, user, now)?;
        if let (Some(id), Some(base)) = (written, inner.note_sessions.get_mut(&session_id)) {
            base.updates.insert(id);
        }
        let (next, merged) = inner.note_session(group_id, note_id)?;
        Ok(NoteSession { session_id: next, merged: merged != text, text: merged, saved: written.is_some() })
    }

    /// Ends a note session; one the core does not hold is nothing.
    pub async fn close_note_session(&self, session_id: Uuid) {
        self.inner.lock().await.note_sessions.remove(&session_id);
    }

    // ---- Files ----

    /// Encrypts and uploads a file into an object's slot; the reference
    /// goes into the object's value (the shell edits the object with it).
    /// Refused (`Forbidden`) for a viewer before anything is sent, like
    /// every write: a new file is the first half of a write to its object,
    /// which a viewer cannot make; the storage service gives a viewer no
    /// upload URL either (`02-storage.md`). A slot holds one file for as
    /// long as the bucket keeps it: a second upload into it is refused by
    /// the server (`already_exists`), since each call seals under a key of
    /// its own and the bucket replaces nothing.
    pub async fn upload_file(&self, group_id: Uuid, object_id: Uuid, slot: String, bytes: Vec<u8>) -> Result<FileRef, CoreError> {
        let mut inner = self.inner.lock().await;
        inner.may_write(group_id)?;
        let content_key = inner.rng.bytes32();
        let stored = seal_blob(&content_key, group_id, object_id, &slot, &bytes);
        let file = FileRef { slot, sha256: sha256(&stored).to_vec(), size: stored.len() as i64, content_key: content_key.to_vec(), name: String::new(), media_type: String::new() };
        inner.put_blob(group_id, &blob_key(group_id, object_id, &file.slot), stored).await?;
        // What `attach_file` left waiting for this slot is not the file
        // any more.
        inner.drop_queued_file(group_id, object_id, &file.slot);
        Ok(file)
    }

    /// Downloads and decrypts a file of an object. `not_found` when the
    /// bucket does not have the file (it keeps one for 28 days),
    /// `unavailable` when the bucket or the presign could not be reached.
    pub async fn download_file(&self, group_id: Uuid, object_id: Uuid, file: FileRef) -> Result<Vec<u8>, CoreError> {
        let inner = self.inner.lock().await;
        // A file attached here and not yet sent is read where it waits.
        let stored = match inner.queued_file(group_id, object_id, &file) {
            Some(stored) => stored,
            None => inner.get_blob(group_id, &blob_key(group_id, object_id, &file.slot)).await?,
        };
        if sha256(&stored).as_slice() != file.sha256.as_slice() {
            return Err(CoreError::Crypto { detail: "the file's bytes are not the ones the object names".into() });
        }
        let content_key: [u8; 32] = file.content_key.as_slice().try_into().map_err(|_| CoreError::Crypto { detail: "a file key is 32 bytes".into() })?;
        if stored.len() < 24 {
            return Err(CoreError::Crypto { detail: "the file is too short to be one".into() });
        }
        let (nonce, ciphertext) = stored.split_at(24);
        let nonce: [u8; 24] = nonce.try_into().expect("24 bytes");
        Ok(xchacha_open(&content_key, &nonce, &blob_aad(group_id, object_id, &file.slot), ciphertext)?)
    }
}

impl Core {
    fn create_with_id(&self, inner: &mut Inner, group_id: Uuid, id: Uuid, parent_id: Option<Uuid>, body: ObjectBody) -> Result<(), CoreError> {
        let user = inner.user()?;
        if inner.is_position(group_id, id) {
            return Err(CoreError::Forbidden { reason: "a position is written by its member's sharing only".into() });
        }
        let object_type = body.object_type();
        body.validate().map_err(|e| CoreError::Invalid { reason: e.to_string() })?;
        let now = inner.now();
        let meta = Meta { parent_id, author: user, authored_at: now, edited_at: now };
        match (object_type.parent(), parent_id) {
            (crate::schema::ParentRule::Never, Some(_)) => return Err(CoreError::Invalid { reason: "this object cannot have a parent".into() }),
            (crate::schema::ParentRule::Required, None) => return Err(CoreError::Invalid { reason: "this object needs a parent".into() }),
            _ => {}
        }
        let mut fields = meta.to_fields();
        fields.extend(body.body_fields());
        inner.store.ensure(group_id);
        inner.syncer().create(group_id, id, object_type, crate::wire::encode(&fields))?;
        Ok(())
    }

    /// The edit behind `edit_object`, and a singleton's second create.
    fn edit_in(inner: &mut Inner, group_id: Uuid, id: Uuid, body: ObjectBody) -> Result<(), CoreError> {
        let user = inner.user()?;
        inner.may_write(group_id)?;
        if inner.is_position(group_id, id) {
            return Err(CoreError::Forbidden { reason: "a position is written by its member's sharing only".into() });
        }
        let current = inner.view(group_id, id).ok_or(CoreError::Unknown { id })?;
        let object_type = current.body.object_type();
        if object_type != body.object_type() {
            return Err(CoreError::Invalid { reason: "an object keeps its type".into() });
        }
        if matches!(object_type.strategy(), crate::schema::Strategy::AppendOnly) {
            return Err(CoreError::Forbidden { reason: format!("a {object_type:?} is append-only: delete it and make another") });
        }
        if author_owned(object_type) && current.author != user {
            return Err(CoreError::Forbidden { reason: format!("only its author edits a {object_type:?}") });
        }
        // An old reader never rewrites a newer object: the body it would
        // write has none of the fields it does not know.
        if let Some(schema_version) = inner.stored_version(group_id, id)
            && !object_type.may_write(schema_version)
        {
            return Err(CoreError::NewerObject { id, schema_version, supported_version: object_type.schema().version });
        }
        body.validate().map_err(|e| CoreError::Invalid { reason: e.to_string() })?;
        let now = inner.now();
        let meta = Meta { parent_id: current.parent_id, author: current.author, authored_at: current.authored_at_ms, edited_at: now.max(current.authored_at_ms) };
        let mut fields = meta.to_fields();
        fields.extend(body.body_fields());
        inner.syncer().edit(group_id, id, crate::wire::encode(&fields))?;
        Ok(())
    }
}

/// Types only their author edits: posts, comments and messages (other
/// members add children), a member's own profile, and every per-user
/// singleton (`06-object-types.md`, "Merge strategy per type").
pub(crate) fn author_owned(object_type: ObjectType) -> bool {
    matches!(object_type, ObjectType::Post | ObjectType::Comment | ObjectType::Message | ObjectType::MemberProfile) || matches!(object_type.strategy(), crate::schema::Strategy::PerUserSingleton)
}

mod derived;
#[cfg(test)]
mod derived_tests;
mod files;
mod location;
#[cfg(test)]
mod location_tests;
mod offline;
mod rotation;
#[cfg(test)]
mod hostile_tests;
pub use files::{FileAnswer, FileWanted};
pub use location::{LocationFixReport, LocationSharing};
pub use offline::{KnownGroups, KnownMembers, KnownSession, SECRET_IDENTITY};
#[cfg(test)]
mod followup_tests;

#[cfg(test)]
mod tests {
    use super::*;
    use crate::harness::{ModelServer, block_on};
    use crate::shell::{FixedClock, MemorySecrets, MemoryStorage, SeededRandom, SoftwareDeviceKey};

    /// A tap on a request, as the holder's screen showed it.
    fn tap(holder: &Core, request: &PendingRequestView) -> Result<(), ApprovalError> {
        block_on(holder.approve_key_request(request.request_id, request.device_id, request.fingerprint.clone(), request.invite_verified))
    }

    /// A phone: a core over the in-memory server, signed in as `user`
    /// through a kept session token, its device registered.
    fn phone(server: &Arc<ModelServer>, n: u8, user: Uuid) -> Arc<Core> {
        let token = format!("tok-{n}");
        server.session(&token, user);
        let secrets = Arc::new(MemorySecrets::new());
        secrets.set_secret(SECRET_SESSION_TOKEN.to_owned(), token);
        let mut rng = CoreRng::from_seed([n; 32]);
        let key = Arc::new(SoftwareDeviceKey::generate(&mut rng));
        let transport: Arc<dyn Transport> = server.clone();
        let core = Core::new(transport, Arc::new(MemoryStorage::new()), secrets, key, Arc::new(SeededRandom::new([n; 32])), Arc::new(FixedClock::at(1_000 + i64::from(n))), "https://app.example".to_owned());
        let identity = block_on(core.restore_session()).unwrap().expect("the kept token signs in");
        assert_eq!(identity.id, user.to_string());
        block_on(core.register_device(if n.is_multiple_of(2) { "ios".to_owned() } else { "android".to_owned() })).unwrap();
        core
    }

    #[test]
    fn the_rules_the_shells_rely_on() {
        let server = Arc::new(ModelServer::new("https://app.example", [3; 32]));
        let (ua, ub) = (Uuid::from_u128(11), Uuid::from_u128(12));
        let a = phone(&server, 1, ua);
        let b = phone(&server, 2, ub);
        let g = block_on(a.create_group(None)).unwrap();
        assert_eq!(block_on(a.list_groups()).unwrap()[0].role, "admin");
        let post = block_on(a.create_object(g, None, ObjectBody::Post(Post { text: "hi".into() }))).unwrap();
        block_on(a.sync()).unwrap();

        // A viewer reads only: refused before the outbox, and writing once
        // promoted.
        let link = block_on(a.create_invite(g, "viewer".into(), 0, 0)).unwrap();
        block_on(a.sync()).unwrap();
        block_on(b.join(link)).unwrap();
        let pending = block_on(a.pending_key_requests()).unwrap();
        tap(&a, &pending[0]).unwrap();
        block_on(b.sync()).unwrap();
        assert_eq!(block_on(b.list_groups()).unwrap()[0].role, "viewer");
        assert!(matches!(block_on(b.create_object(g, None, ObjectBody::Post(Post { text: "no".into() }))), Err(CoreError::Forbidden { .. })));
        assert!(matches!(block_on(b.delete_object(g, post)), Err(CoreError::Forbidden { .. })));
        assert!(matches!(block_on(b.save_note(g, post, "no".into())), Err(CoreError::Forbidden { .. })), "a note's session is a write");
        let held = block_on(b.list_objects(g));
        assert!(held.iter().all(|o| !o.pending), "nothing entered the outbox: {held:?}");
        block_on(a.set_member_role(g, ub, "member".into())).unwrap();
        block_on(b.sync()).unwrap();
        assert_eq!(block_on(b.list_groups()).unwrap()[0].role, "member");
        let reply = block_on(b.create_object(g, Some(post), ObjectBody::Comment(Comment { text: "yes".into() }))).unwrap();
        block_on(b.sync()).unwrap();
        block_on(a.sync()).unwrap();

        // Append-only and author-owned types.
        let pool = a.general_pool_id(g);
        block_on(a.create_object_with_id(g, pool, None, ObjectBody::ExpensePool(ExpensePool { title: "General".into(), archived: false }))).unwrap();
        let settlement = block_on(a.create_object(g, Some(pool), ObjectBody::Settlement(Settlement { from: ua, to: ub, amount: 500, currency: "EUR".into(), date: 0 }))).unwrap();
        assert!(matches!(block_on(a.edit_object(g, settlement, ObjectBody::Settlement(Settlement { from: ua, to: ub, amount: 600, currency: "EUR".into(), date: 0 }))), Err(CoreError::Forbidden { .. })));
        assert!(matches!(block_on(a.edit_object(g, reply, ObjectBody::Comment(Comment { text: "edited".into() }))), Err(CoreError::Forbidden { .. })), "another member's comment");
        let me = block_on(a.create_object(g, None, ObjectBody::MemberProfile(MemberProfile { display_name: "A".into(), ..Default::default() }))).unwrap();
        assert_eq!(me, a.member_profile_id(g, ua));
        block_on(a.sync()).unwrap();
        block_on(b.sync()).unwrap();
        assert!(matches!(block_on(b.edit_object(g, me, ObjectBody::MemberProfile(MemberProfile { display_name: "B?".into(), ..Default::default() }))), Err(CoreError::Forbidden { .. })), "another member's profile");
        block_on(b.edit_object(g, reply, ObjectBody::Comment(Comment { text: "edited".into() }))).unwrap();

        // A singleton created again is an edit: one reaction per user per
        // target, the general pool created once more is renamed.
        let first = block_on(b.create_object(g, Some(post), ObjectBody::Reaction(Reaction { emoji: "x".into() }))).unwrap();
        let again = block_on(b.create_object(g, Some(post), ObjectBody::Reaction(Reaction { emoji: "y".into() }))).unwrap();
        assert_eq!(first, again);
        block_on(b.sync()).unwrap();
        block_on(a.sync()).unwrap();
        let reactions: Vec<ObjectView> = block_on(a.list_objects(g)).into_iter().filter(|o| matches!(o.body, ObjectBody::Reaction(_))).collect();
        assert_eq!(reactions.len(), 1);
        assert!(matches!(&reactions[0].body, ObjectBody::Reaction(Reaction { emoji }) if emoji == "y"));
        block_on(a.create_object_with_id(g, pool, None, ObjectBody::ExpensePool(ExpensePool { title: "Shared".into(), archived: false }))).unwrap();
        assert!(matches!(&block_on(a.read_object(g, pool)).unwrap().body, ObjectBody::ExpensePool(ExpensePool { title, .. }) if title == "Shared"));

        // A tombstone's files go from the bucket; a dropped edit and a served
        // history request are in the report.
        let photo = block_on(a.create_object(g, Some(post), ObjectBody::Photo(Photo { width: 1, height: 1, ..Default::default() }))).unwrap();
        block_on(a.upload_file(g, photo, "full".into(), vec![1; 10])).unwrap();
        assert!(server.bucket_has(&blob_key(g, photo, "full")));
        block_on(a.sync()).unwrap();
        block_on(b.sync()).unwrap();
        block_on(b.edit_object(g, reply, ObjectBody::Comment(Comment { text: "late".into() }))).unwrap();
        block_on(a.delete_object(g, post)).unwrap();
        block_on(a.sync()).unwrap();
        assert!(!server.bucket_has(&blob_key(g, photo, "full")), "the photo's file went with the post");
        let report = block_on(b.sync()).unwrap();
        assert_eq!(report.edits_dropped, vec![DroppedEdit { group_id: g, object_id: reply }], "{report:?}");
        server.relay.advance(crate::harness::WINDOW_MS + 3_600_000);
        server.relay.evict();
        let a2 = phone(&server, 4, ua);
        block_on(a2.sync()).unwrap();
        block_on(a.approve_pairing(block_on(a2.pairing_code()))).unwrap();
        block_on(a2.sync()).unwrap();
        let report = block_on(a.sync()).unwrap();
        assert_eq!(report.history_served, 1, "{report:?}");
        block_on(a2.sync()).unwrap();
        assert_eq!(block_on(a2.list_groups()).unwrap()[0].phase, "holder");
    }

    #[test]
    fn two_phones_share_a_group_through_the_whole_facade() {
        let server = Arc::new(ModelServer::new("https://app.example", [1; 32]));
        let (ua, ub) = (Uuid::from_u128(1), Uuid::from_u128(2));
        let a = phone(&server, 1, ua);
        let b = phone(&server, 2, ub);
        assert_eq!(block_on(a.user_id()), Some(ua));

        // A makes the group, its profile and an invite link; B joins.
        let g = block_on(a.create_group(None)).unwrap();
        let profile = block_on(a.create_object(g, None, ObjectBody::GroupProfile(GroupProfile { name: "Us".into(), ..Default::default() }))).unwrap();
        assert_eq!(profile, a.group_profile_id(g));
        let report = block_on(a.sync()).unwrap();
        assert!(report.changed.contains(&g), "{report:?}");
        assert!(report.failed.is_empty(), "{report:?}");
        let link = block_on(a.create_invite(g, "member".into(), 0, 0)).unwrap();
        assert!(link.starts_with("/join/"), "{link}");
        block_on(a.sync()).unwrap();
        let joined = block_on(b.join(link)).unwrap();
        assert_eq!(joined.group_id, g);
        assert!(!block_on(b.list_groups()).unwrap()[0].holds_keys);

        // A sees the request with the invite vouching for it, approves.
        let pending = block_on(a.pending_key_requests()).unwrap();
        assert_eq!(pending.len(), 1, "{pending:?}");
        assert_eq!(pending[0].invite_verified, Some(true));
        assert_eq!(pending[0].fingerprint, block_on(b.fingerprint()));
        assert_eq!(pending[0].user_id, ub);
        assert!(!pending[0].needs_pairing, "the invite's secret is what the keys are sealed under");
        tap(&a, &pending[0]).unwrap();
        let report = block_on(b.sync()).unwrap();
        assert_eq!(report.keys_received, vec![g], "{report:?}");
        assert!(report.changed.contains(&g));
        assert!(block_on(b.list_groups()).unwrap()[0].holds_keys);
        let objects = block_on(b.list_objects(g));
        assert!(objects.iter().any(|o| matches!(&o.body, ObjectBody::GroupProfile(p) if p.name == "Us")), "{objects:?}");

        // B posts; A sees it; A edits it; B sees the edit.
        let post = block_on(b.create_object(g, None, ObjectBody::Post(Post { text: "hello".into() }))).unwrap();
        assert!(block_on(b.read_object(g, post)).unwrap().pending);
        block_on(b.sync()).unwrap();
        block_on(a.sync()).unwrap();
        let seen = block_on(a.read_object(g, post)).unwrap();
        assert_eq!((seen.author, seen.pending, seen.seq > 0), (ub, false, true));
        assert!(matches!(block_on(a.edit_object(g, post, ObjectBody::Post(Post { text: "hello!".into() }))), Err(CoreError::Forbidden { .. })), "another member's post");
        block_on(b.edit_object(g, post, ObjectBody::Post(Post { text: "hello!".into() }))).unwrap();
        block_on(b.sync()).unwrap();
        block_on(a.sync()).unwrap();
        assert!(matches!(block_on(a.read_object(g, post)).unwrap().body, ObjectBody::Post(Post { ref text }) if text == "hello!"));
        assert!(matches!(block_on(a.create_object(g, None, ObjectBody::Comment(Comment { text: "x".into() }))), Err(CoreError::Invalid { .. })), "a comment needs a parent");

        // Notes.
        let note = block_on(a.create_object(g, None, ObjectBody::Note(Note { title: "List".into() }))).unwrap();
        assert!(block_on(a.save_note(g, note, "milk\n".into())).unwrap());
        assert!(!block_on(a.save_note(g, note, "milk\n".into())).unwrap(), "nothing new");
        block_on(a.sync()).unwrap();
        block_on(b.sync()).unwrap();
        assert_eq!(block_on(b.read_note(g, note)).unwrap(), "milk\n");

        // Files: a photo under the post, its bytes in the bucket.
        let photo = block_on(b.create_object(g, Some(post), ObjectBody::Photo(Photo { width: 1, height: 1, ..Default::default() }))).unwrap();
        let file = block_on(b.upload_file(g, photo, "full".into(), vec![7; 1000])).unwrap();
        assert!(server.bucket_has(&blob_key(g, photo, "full")));
        assert_eq!(file.size, 1000 + 24 + 16);
        block_on(b.edit_object(g, photo, ObjectBody::Photo(Photo { width: 1, height: 1, full: Some(file.clone()), ..Default::default() }))).unwrap();
        block_on(b.sync()).unwrap();
        block_on(a.sync()).unwrap();
        let ObjectBody::Photo(p) = block_on(a.read_object(g, photo)).unwrap().body else { panic!("a photo") };
        assert_eq!(block_on(a.download_file(g, photo, p.full.unwrap())).unwrap(), vec![7; 1000]);

        // Deleting the post takes the photo with it.
        block_on(b.delete_object(g, post)).unwrap();
        block_on(b.sync()).unwrap();
        block_on(a.sync()).unwrap();
        assert!(block_on(a.read_object(g, post)).is_none());
        assert!(block_on(a.read_object(g, photo)).is_none());

        // A's second phone: a member without keys asks. No invite vouches
        // for it, so nothing is shared with it that a tap could seal the
        // keys under: A scans its pairing code, and it catches up on
        // everything.
        let a2 = phone(&server, 3, ua);
        let report = block_on(a2.sync()).unwrap();
        assert!(report.keys_received.is_empty() && report.failed.is_empty(), "{report:?}");
        let pending = block_on(a.pending_key_requests()).unwrap();
        assert_eq!(pending.len(), 1, "{pending:?}");
        assert_eq!((pending[0].invite_verified, pending[0].needs_pairing), (None, true), "no invite: its pairing code decides");
        assert_eq!(tap(&a, &pending[0]), Err(ApprovalError::NeedsPairing { device_id: pending[0].device_id }));
        assert!(block_on(a2.sync()).unwrap().keys_received.is_empty(), "a tap handed over nothing");
        assert_eq!(block_on(a.approve_pairing(block_on(a2.pairing_code()))).unwrap().len(), 1);
        let report = block_on(a2.sync()).unwrap();
        assert_eq!(report.keys_received, vec![g]);
        assert_eq!(block_on(a2.read_note(g, note)).unwrap(), "milk\n");

        // B is removed; A rotates; what A writes after is not B's to read.
        block_on(a.remove_member(g, ub)).unwrap();
        block_on(a.rotate_keys(g)).unwrap();
        let after = block_on(a.create_object(g, None, ObjectBody::Post(Post { text: "after".into() }))).unwrap();
        block_on(a.sync()).unwrap();
        let report = block_on(b.sync()).unwrap();
        assert!(report.changed.is_empty(), "B is in no group now: {report:?}");
        assert!(block_on(b.read_object(g, after)).is_none());
        let report = block_on(a2.sync()).unwrap();
        assert_eq!(report.keys_received, vec![g], "the rotation reached A's other phone: {report:?}");
        assert!(block_on(a2.read_object(g, after)).is_some());

        // A reopened core over the same storage and secrets holds the same.
        let storage = Arc::new(MemoryStorage::new());
        let secrets = Arc::new(MemorySecrets::new());
        secrets.set_secret(SECRET_SESSION_TOKEN.to_owned(), "tok-9".to_owned());
        server.session("tok-9", ua);
        let mut rng = CoreRng::from_seed([9; 32]);
        let key = Arc::new(SoftwareDeviceKey::generate(&mut rng));
        let transport: Arc<dyn Transport> = server.clone();
        let fresh = Core::new(transport.clone(), storage.clone(), secrets.clone(), key.clone(), Arc::new(SeededRandom::new([9; 32])), Arc::new(FixedClock::at(5_000)), "https://app.example".to_owned());
        block_on(fresh.restore_session()).unwrap();
        block_on(fresh.register_device("web".to_owned())).unwrap();
        block_on(fresh.sync()).unwrap();
        block_on(a.approve_pairing(block_on(fresh.pairing_code()))).unwrap();
        block_on(fresh.sync()).unwrap();
        let device_id = block_on(fresh.device_id());
        drop(fresh);
        let again = Core::new(transport, storage, secrets, key, Arc::new(SeededRandom::new([9; 32])), Arc::new(FixedClock::at(6_000)), "https://app.example".to_owned());
        assert_eq!(block_on(again.device_id()), device_id, "the device id is kept");
        assert!(block_on(again.list_objects(g)).iter().any(|o| o.id == after), "the store and the keys are kept");
    }
}
