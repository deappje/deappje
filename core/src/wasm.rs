//! The core for the browser (`docs/01-deappje/01-architecture.md`, "The
//! shells"): wasm-bindgen exports of [`Core`](crate::facade::Core) and, for
//! the web client's tests, of [`ModelServer`] and
//! [`SoftwareDeviceKey`](crate::shell::SoftwareDeviceKey). The shell hands
//! the seams in as plain JavaScript objects with the methods of `Random`,
//! `Clock`, `Secrets`, `DeviceKey`, `Storage` and `Transport` (its `send`
//! returns a Promise); this module wraps each in a type implementing the
//! core's trait. Every `Core` method is a method returning a Promise; what
//! crosses it crosses as plain objects, with the core's field names
//! (`TYPES` is their TypeScript, which wasm-bindgen writes into the glue's
//! `.d.ts`), an id as its text and a failure as an `Error` whose `kind`
//! names the [`CoreError`] variant.
//!
//! Only on wasm32: on the host the phones' UniFFI exports are the bindings.

#![cfg(target_arch = "wasm32")]

use std::sync::Arc;

use js_sys::{Array, Object, Promise, Reflect, Uint8Array};
use uuid::Uuid;
use wasm_bindgen::prelude::*;
use wasm_bindgen_futures::JsFuture;

use crate::connect::Membership;
use crate::facade::{Core, CoreError, DeviceView, GroupView, JoinResult, NoteSession, PendingRequestView, SyncFailure, SyncReport};
use crate::harness::{ModelServer, ServerPart};
use crate::kratos::{Identity, LoginStart};
use crate::shell::{Clock, DeviceKey, Random, Secrets, SoftwareDeviceKey, Storage};
use crate::transport::{Header, Request, Response, Transport, TransportError};

/// The TypeScript of everything that crosses: the seams a shell provides
/// and the records the core answers with. Kept beside the Rust it mirrors;
/// a record's fields are the core's, in the core's names.
#[wasm_bindgen(typescript_custom_section)]
const TYPES: &str = r#"
/** Entropy: 32 random bytes per call (`crypto.getRandomValues`). */
export interface RandomSeam {
    randomBytes(): Uint8Array;
}

/** The wall clock, milliseconds since the Unix epoch (`Date.now()`). */
export interface ClockSeam {
    nowMs(): number;
}

/** Small named strings: the device id and the session token. */
export interface SecretsSeam {
    getSecret(name: string): string | undefined;
    setSecret(name: string, value: string): void;
    deleteSecret(name: string): void;
}

/**
 * The device's X25519 key; the private half never reaches the core. Both
 * methods are synchronous, which is why a WebCrypto key cannot be one yet
 * (`crypto.subtle.deriveBits` only answers a Promise): `SoftwareDeviceKey`
 * is the implementation the browser has today.
 */
export interface DeviceKeySeam {
    publicKeyBytes(): Uint8Array;
    dhBytes(theirPublic: Uint8Array): Uint8Array;
}

/**
 * Named blobs the core writes through on every change and reads back
 * whole when it opens. The bytes handed to `put` are the shell's to keep.
 */
export interface StorageSeam {
    get(key: string): Uint8Array | undefined;
    put(key: string, value: Uint8Array): void;
    delete(key: string): void;
    keys(prefix: string): string[];
}

export interface TransportHeader {
    name: string;
    value: string;
}

/** One HTTP request as the core hands it over; `body` is empty for a GET. */
export interface TransportRequest {
    method: string;
    url: string;
    headers: TransportHeader[];
    body: Uint8Array;
}

/** What came back; header names lowercased. */
export interface TransportResponse {
    status: number;
    headers: TransportHeader[];
    body: Uint8Array;
}

/**
 * HTTP as the shell does it (`fetch` in a browser). A rejected Promise is
 * the network failing, never the server answering.
 */
export interface TransportSeam {
    send(request: TransportRequest): Promise<TransportResponse>;
}

/** The signed-in identity, as Kratos's whoami has it. */
export interface Identity {
    id: string;
    email?: string;
}

/** A native sign-in under way (the phones' flow; the browser signs in by redirect). */
export interface LoginStart {
    flow_id: string;
    browser_url: string;
    exchange_code: string;
}

/** A group as the device knows it. */
export interface GroupView {
    id: string;
    parent_group_id?: string;
    /** Without a key the device can read nothing of it. */
    holds_keys: boolean;
    /** Where the device stands in the group's log. */
    phase: "new" | "catching_up" | "holder";
    /** The caller's role in it; empty when the server did not say. */
    role: "admin" | "member" | "viewer" | "";
}

export interface Membership {
    id: string;
    group_id: string;
    user_id: string;
    role: "admin" | "member" | "viewer";
    joined_at_ms: number;
}

/** Who is signed in, as far as the device knows (`knownSession`). */
export interface KnownSession {
    identity: Identity;
    /** The server said so just now; otherwise this is who the kept session last signed in as, and it could not be reached. */
    fresh: boolean;
}

/** The groups the user is in, as far as the device knows (`knownGroups`). */
export interface KnownGroups {
    groups: GroupView[];
    /** The server said so just now; otherwise this is what it said last, and it could not be reached. */
    fresh: boolean;
}

/** A group's members, as far as the device knows (`knownMembers`). */
export interface KnownMembers {
    members: Membership[];
    /** The server said so just now; otherwise this is what it said last, and it could not be reached. */
    fresh: boolean;
}

/** A device that holds a group's keys. */
export interface DeviceView {
    device_id: string;
    user_id: string;
    platform: string;
    /** The fingerprint of its public key, what its own screen shows. */
    fingerprint: string;
    /** Whether it is the device asking. */
    this_device: boolean;
}

/** What joining through a link did: the key request waits for a holder's approval. */
export interface JoinResult {
    group_id: string;
    request_id: string;
}

/** A key request as the approving screen shows it. */
export interface PendingRequestView {
    request_id: string;
    group_id: string;
    device_id: string;
    user_id: string;
    platform: string;
    /** What the requesting device shows on its screen. */
    fingerprint: string;
    /** Whether the invite it came through vouches for it; absent when it came through none this device knows. */
    invite_verified?: boolean;
    created_at_ms: number;
    /**
     * Whether `approveKeyRequest` cannot approve it (`needs_pairing`): no invite this device holds vouches for it
     * and the group is no subgroup whose parent's key this device holds. Approve that device with its pairing code.
     */
    needs_pairing: boolean;
}

export interface InvalidWrite {
    group_id: string;
    object_id: string;
    reason: string;
}

export interface PinAlert {
    device_id: string;
    pinned: string;
    offered: string;
}

/** An edit dropped at sync: its object was deleted meanwhile. */
export interface DroppedEdit {
    group_id: string;
    object_id: string;
}

/** What a sync did. */
export interface SyncReport {
    /** Groups whose rows changed: re-read them. */
    changed: string[];
    keys_received: string[];
    started_over: string[];
    invalid: InvalidWrite[];
    pin_alerts: PinAlert[];
    /** Groups where a sync failed, with why, as text; the rest went on. A line for a log, with the step that failed: what is shown is worded from `failures`. */
    failed: string[];
    /** What did not go, by group and kind: one per line of `failed`. */
    failures: SyncFailure[];
    /** History requests this device served, one upload each. */
    history_served: number;
    /** Edits dropped because their object was deleted meanwhile. */
    edits_dropped: DroppedEdit[];
    /** Messages this sync deleted for their age (`message_retention_months`), per group. */
    retention_swept: RetentionSweep[];
    /** Groups this device holds that are not the user's any more, told once per run; what it holds of them stays until `forgetGroup`. */
    groups_gone: GoneGroup[];
    /** Writes the server refused for good; they left the outbox. What may still land (an outage) stays in it. */
    writes_refused: RefusedWrite[];
    /** Objects another device misses the file of and this one holds: where the shell still has the bytes, `supplyFile` puts the file back. */
    files_wanted: FileWanted[];
    /** What became of this device's `requestFile`s. */
    files_answered: FileAnswer[];
    /** Groups this sync minted the next key generation for, because a member is gone since the last one. */
    keys_rotated: string[];
    /** How many files attached with `attachFile` this sync put into the bucket. */
    files_uploaded: number;
    /** Groups where this device's sharing of its position reached its end in this sync (the browser never shares). */
    sharing_ended: string[];
}

/**
 * A part of a sync that did not go. `unreachable`: the server could not be reached, nothing was decided (offline);
 * `server_failed`: it was reached and failed; `refused`: it answered no, with its `code`; `no_key`: the device holds
 * no key the step needed; `other`: anything else, in `detail`.
 */
export interface SyncFailure {
    /** The group it was for, when it was for one. */
    group_id?: string;
    kind: "unreachable" | "server_failed" | "refused" | "no_key" | "other";
    /** `refused` only: the code, lowercase as the protocol names it. */
    code?: string;
    /** `server_failed`, `refused` and `other`: the words. */
    detail?: string;
}

/** A position to show on a group's map now (`liveLocations`): never one past its end. */
export interface LiveLocation {
    user_id: string;
    geo: Geo;
    /** How far off the fix may be, in metres. */
    accuracy_m: number;
    /** When the fix was taken. */
    recorded_at_ms: number;
    /** How old it is now: a still phone writes nothing, so an old fix may be a phone that has not moved. */
    age_ms: number;
    /** When their sharing ends. */
    until_ms: number;
    /** The signed-in user's own. */
    mine: boolean;
}

/** An object another device misses the file of (the bucket keeps a file for 28 days). */
export interface FileWanted {
    group_id: string;
    object_id: string;
    /** The file the object names: its slot, size and hash. */
    file: FileRef;
}

/** What became of a `requestFile`. */
export interface FileAnswer {
    group_id: string;
    object_id: string;
    /** A holder put the file back: download it again. Otherwise nobody did while the relay kept the request (28 days). */
    restored: boolean;
}

/**
 * A write the server refused for good at sync (a member who is a viewer by the time it is pushed, a value the
 * server will never take): it left the outbox and the object is as the server has it again.
 */
export interface RefusedWrite {
    group_id: string;
    object_id: string;
    write: "create" | "edit" | "delete";
    /** Why, in the server's words. */
    reason: string;
    /** What this device had written, for a create and an edit: the words that did not go. */
    body?: ObjectBody;
    /** A note's writing (`NoteUpdate`, whose body is bytes) only: the note's text with it, as the person had it. */
    text?: string;
}

/** A group this device holds rows or keys of that is not the user's any more. */
export interface GoneGroup {
    group_id: string;
    /** An admin deleted it; otherwise the user left it elsewhere or was removed. */
    deleted: boolean;
}

/** Messages a sync deleted because they outlived the group's retention: this device was the first to notice. */
export interface RetentionSweep {
    group_id: string;
    /** How many messages went, thread replies under them included. */
    messages: number;
}

/**
 * A note open in an editor (`openNote`, `saveNoteSession`): the session to continue from and the text the
 * editor shows from here on.
 */
export interface NoteSession {
    /** What the text stands on, kept by the core while the page lives: hand it to the next `saveNoteSession`. */
    session_id: string;
    /** The note with everything this device holds merged in. */
    text: string;
    /** Whether the save wrote a `note_update`; false from `openNote`. */
    saved: boolean;
    /** Whether `text` differs from the text handed in: someone else's change is in it. */
    merged: boolean;
}

/** A part of the model server a test takes down by itself (`ModelServer.setOutageOf`). */
export type ServerPart = "group" | "relay" | "device" | "storage" | "bucket" | "kratos";

/** A file in the bucket, inside its object's value. Byte fields cross as number arrays. */
export interface FileRef {
    slot: string;
    sha256: number[];
    size: number;
    content_key: number[];
    /** The file's name as its uploader had it; set it on what `uploadFile` answers. Empty or absent when none was given. */
    name?: string;
    /** The file's media type (`application/pdf`); set it on what `uploadFile` answers. Empty or absent when unknown. */
    media_type?: string;
}

export type ObjectTypeName =
    | "GroupProfile" | "MemberProfile" | "InviteSecret" | "Post" | "Photo" | "Album" | "Comment" | "Reaction"
    | "TodoList" | "TodoItem" | "Note" | "NoteUpdate" | "Expense" | "Settlement" | "TicketShare" | "ExpensePool"
    | "Event" | "Poll" | "Vote" | "Message" | "Venue";

/** The typed body of an object: the type's name and its fields, in the core's names. */
export type ObjectBody =
    | { type: "Post"; fields: { text: string } }
    | { type: "GroupProfile"; fields: { name: string; description: string; avatar: number[]; message_retention_months?: number; kind: "Group" | "Chat" } }
    | { type: "Comment"; fields: { text: string } }
    | { type: "Note"; fields: { title: string } }
    | { type: Exclude<ObjectTypeName, "Post" | "GroupProfile" | "Comment" | "Note">; fields: Record<string, unknown> };

/** An object as a screen shows it. */
export interface ObjectView {
    id: string;
    parent_id?: string;
    author: string;
    authored_at_ms: number;
    edited_at_ms: number;
    /** Its seq on the server; 0 while a create is not yet accepted. */
    seq: number;
    /** Whether a write of this device is not yet accepted. */
    pending: boolean;
    body: ObjectBody;
}

/** What an entry of the timeline is. */
export type TimelineKind =
    | "post" | "photo_added" | "album_created" | "commented" | "reacted" | "list_created" | "todo_added" | "todo_ticked"
    | "note_created" | "note_edited" | "pool_created" | "expense_added" | "settled" | "event_created" | "poll_started"
    | "voted" | "message_sent" | "thread_reply" | "venue_added";

/** How many reacted with one emoji. */
export interface ReactionCount {
    emoji: string;
    count: number;
    /** Whether the signed-in user is one of them. */
    mine: boolean;
}

/** One entry of the timeline: a post, or activity folded into one line ("Anna added 12 photos to Summer"). */
export interface TimelineEntry {
    /** Where it happened: the group asked for, or a subgroup of it. */
    group_id: string;
    kind: TimelineKind;
    /** Who did it; absent where the value cannot say (`todo_ticked`). */
    actor?: string;
    /** The newest event folded in: entries sort by it, newest first. */
    at_ms: number;
    first_at_ms: number;
    /** How many events were folded in. */
    count: number;
    /** The objects of those events, newest first; a post's own id. */
    object_ids: string[];
    /** The parent the events share: the album, the list, the note, the pool, the poll, the thread, what was commented on. */
    subject_id?: string;
    /** The subject's type, empty without one or when the device does not hold it. */
    subject_type: ObjectTypeName | "";
    /** The subject's title, question or first line. */
    subject_title: string;
    /** A post only: edited after it was made. */
    edited: boolean;
    /** A post only: its photos, oldest first. */
    photo_ids: string[];
    /** A post only: its comments, oldest first. */
    comment_ids: string[];
    /** A post only: its reactions per emoji, the most used first. */
    reactions: ReactionCount[];
}

/** A position on the map, degrees. */
export interface Geo {
    lat: number;
    lng: number;
}

/**
 * One entry of the calendar: an event, one occurrence of a yearly event, or a member's birthday in one year.
 * An all-day entry is its days (`first_day` to `last_day`, both inclusive, wherever the reader is); a timed
 * one its instants, and which local day it falls on is the shell's to say.
 */
export interface CalendarEntry {
    /** Names the entry among a group's, the same on every device: the object's id, with `@<year>` for a yearly occurrence. */
    key: string;
    kind: "event" | "birthday";
    /** The event, or the member profile the birthday comes from. */
    object_id: string;
    /** A birthday only: whose. */
    user_id?: string;
    /** The event's title; a birthday's is the member's display name. */
    title: string;
    all_day: boolean;
    /** The instant, or midnight UTC of `first_day`. */
    starts_ms: number;
    /** The instant, or midnight UTC of `last_day`. */
    ends_ms: number;
    /** `YYYY-MM-DD`: an all-day entry's own first day; a timed one's UTC date. */
    first_day: string;
    /** `YYYY-MM-DD`, inclusive. */
    last_day: string;
    location: string;
    geo?: Geo;
    /** One occurrence of an entry that recurs every year. */
    yearly: boolean;
    /** A yearly entry only: the years since its first; the age a birthday brings, absent without a birth year. */
    years?: number;
}

/** What one participant bears of an expense, in minor units. */
export interface ExpenseShare {
    user_id: string;
    amount: number;
}

/** One person's standing in a pool, in one currency, in minor units. */
export interface Balance {
    user_id: string;
    /** What they paid for expenses. */
    paid: number;
    /** What they bear of the expenses. */
    share: number;
    /** What they handed others in settlements. */
    sent: number;
    /** What others handed them in settlements. */
    received: number;
    /** `paid - share + sent - received`: positive is owed, negative owes. */
    net: number;
}

/** A payment that would settle part of a pool: `from` pays `to`. */
export interface Transfer {
    from: string;
    to: string;
    amount: number;
}

/** A pool's standing in one currency (nothing is converted). */
export interface CurrencyBalances {
    currency: string;
    /** The sum of the pool's expenses in it. */
    total: number;
    /** Everyone who paid, shared, sent or received in it, by user id. */
    balances: Balance[];
    /** The payments that would bring every balance to zero ("settle up"). */
    settle_up: Transfer[];
}

/** An expense pool with its balances. */
export interface PoolBalances {
    pool_id: string;
    title: string;
    archived: boolean;
    /** The group's general pool. */
    general: boolean;
    expenses: number;
    settlements: number;
    /** Every balance in it is zero. */
    settled: boolean;
    /** Settled, not empty, not archived yet and not the general pool: the shell may offer to archive it. */
    archivable: boolean;
    currencies: CurrencyBalances[];
    /** Expenses and settlements left out because their value breaks the type's invariants. */
    skipped: string[];
}

/** An answer on one option of a poll. */
export type AnswerKind = "No" | "Yes" | "Maybe";

/** The answers on one option of a poll; `yes + maybe + no` is the number of voters. */
export interface OptionTally {
    option_id: string;
    /** Its text, for a choice. */
    text: string;
    /** Its slot, milliseconds since the epoch, for dates. */
    slot?: number;
    yes: number;
    maybe: number;
    /** Voters who said no or did not answer it. */
    no: number;
    yes_voters: string[];
    maybe_voters: string[];
    /** The signed-in user's answer on it; absent when they have not voted. */
    mine?: AnswerKind;
}

/** A poll's tally, the same for a choice and for dates. */
export interface PollTally {
    poll_id: string;
    kind: "Choice" | "Dates";
    multi: boolean;
    /** How many users voted. */
    voters: number;
    /** Whether the signed-in user voted. */
    voted: boolean;
    /** Whether `closes_at` has passed on this device's clock. */
    closed: boolean;
    /** The options in `pos` order. */
    options: OptionTally[];
    /** The options with the most yes and, among those, the most maybe; empty while nobody said either. */
    leading: string[];
}

/** The sections of a group's screen, in the order the shells show them. */
export type GroupSection = "timeline" | "chat" | "photos" | "lists" | "notes" | "calendar" | "polls" | "money" | "places";

export interface SectionUnread {
    section: GroupSection;
    count: number;
}

/** A group's unread counts: what others made or changed since this device last looked. */
export interface GroupUnread {
    group_id: string;
    /** The sum over its sections. */
    total: number;
    /** Every section in order, zeros included. */
    sections: SectionUnread[];
}

/**
 * An export: a ZIP archive a person reads without the app (`index.html` per group, the objects as `data.json`,
 * avatars and thumbnails as image files; `README.txt` in it says what is where).
 */
export interface ExportBundle {
    /** `deappje-<group>-<date>.zip`. */
    file_name: string;
    /** `application/zip`. */
    mime_type: string;
    bytes: Uint8Array;
    groups: number;
    objects: number;
}

/**
 * How `approvePairing` refuses a scan (its `name` is `PairingError`; a failure to approve a good code is a
 * `CoreError` like any other).
 */
export interface PairingError extends Error {
    /** The text is no pairing code; the device has no request this one may approve; the server offers another key than the device showed. */
    kind: "not_a_code" | "no_request" | "mismatch";
    /** The device scanned, but for `not_a_code`. */
    device_id?: string;
    /** `mismatch` only: the fingerprint of the key the QR was made from. */
    shown?: string;
    /** `mismatch` only: the fingerprint of the key the request carries. */
    offered?: string;
}

/**
 * How `approveKeyRequest` refuses (its `name` is `ApprovalError`; a failure to approve a request that was as
 * shown is a `CoreError` like any other).
 */
export interface ApprovalError extends Error {
    /**
     * The request is no longer open; the server now offers another device, key or invite under it than the screen
     * showed; nothing is shared with the asking device that its keys could be sealed under (use its pairing code).
     */
    kind: "gone" | "changed" | "needs_pairing";
    /** The device the screen showed, but for `gone`. */
    device_id?: string;
    /** `changed` only: the fingerprint the screen showed. */
    shown?: string;
    /** `changed` only: the fingerprint of the key the request carries now. */
    offered?: string;
}

/** How a Core method fails: `kind` is the core's error variant, `code` the server's answer for an `api` one. */
export interface CoreError extends Error {
    kind: "api" | "not_signed_in" | "no_key" | "invalid" | "forbidden" | "unknown" | "login" | "link" | "crypto" | "pin" | "newer_object";
    code?: string;
}
"#;

#[wasm_bindgen]
extern "C" {
    /// A `RandomSeam`.
    #[wasm_bindgen(typescript_type = "RandomSeam")]
    pub type JsRandom;
    #[wasm_bindgen(method, js_name = randomBytes)]
    fn random_bytes(this: &JsRandom) -> Vec<u8>;

    /// A `ClockSeam`.
    #[wasm_bindgen(typescript_type = "ClockSeam")]
    pub type JsClock;
    #[wasm_bindgen(method, js_name = nowMs)]
    fn now_ms(this: &JsClock) -> f64;

    /// A `SecretsSeam`.
    #[wasm_bindgen(typescript_type = "SecretsSeam")]
    pub type JsSecrets;
    #[wasm_bindgen(method, js_name = getSecret)]
    fn get_secret(this: &JsSecrets, name: &str) -> Option<String>;
    #[wasm_bindgen(method, js_name = setSecret)]
    fn set_secret(this: &JsSecrets, name: &str, value: &str);
    #[wasm_bindgen(method, js_name = deleteSecret)]
    fn delete_secret(this: &JsSecrets, name: &str);

    /// A `DeviceKeySeam`.
    #[wasm_bindgen(typescript_type = "DeviceKeySeam")]
    pub type JsDeviceKey;
    #[wasm_bindgen(method, js_name = publicKeyBytes)]
    fn public_key_bytes(this: &JsDeviceKey) -> Vec<u8>;
    #[wasm_bindgen(method, js_name = dhBytes)]
    fn dh_bytes(this: &JsDeviceKey, their_public: Vec<u8>) -> Vec<u8>;

    /// A `StorageSeam`.
    #[wasm_bindgen(typescript_type = "StorageSeam")]
    pub type JsStorage;
    #[wasm_bindgen(method)]
    fn get(this: &JsStorage, key: &str) -> Option<Vec<u8>>;
    #[wasm_bindgen(method)]
    fn put(this: &JsStorage, key: &str, value: Vec<u8>);
    #[wasm_bindgen(method)]
    fn delete(this: &JsStorage, key: &str);
    #[wasm_bindgen(method)]
    fn keys(this: &JsStorage, prefix: &str) -> JsValue;

    /// A `TransportSeam`.
    #[wasm_bindgen(typescript_type = "TransportSeam")]
    pub type JsTransport;
    #[wasm_bindgen(method, catch)]
    fn send(this: &JsTransport, request: JsValue) -> Result<Promise, JsValue>;
}

impl Random for JsRandom {
    fn random_bytes(&self) -> Vec<u8> {
        JsRandom::random_bytes(self)
    }
}

impl Clock for JsClock {
    fn now_ms(&self) -> i64 {
        JsClock::now_ms(self) as i64
    }
}

impl Secrets for JsSecrets {
    fn get_secret(&self, name: String) -> Option<String> {
        JsSecrets::get_secret(self, &name)
    }

    fn set_secret(&self, name: String, value: String) {
        JsSecrets::set_secret(self, &name, &value)
    }

    fn delete_secret(&self, name: String) {
        JsSecrets::delete_secret(self, &name)
    }
}

impl DeviceKey for JsDeviceKey {
    fn public_key_bytes(&self) -> Vec<u8> {
        JsDeviceKey::public_key_bytes(self)
    }

    fn dh_bytes(&self, their_public: Vec<u8>) -> Vec<u8> {
        JsDeviceKey::dh_bytes(self, their_public)
    }
}

impl Storage for JsStorage {
    fn get(&self, key: String) -> Option<Vec<u8>> {
        JsStorage::get(self, &key)
    }

    fn put(&self, key: String, value: Vec<u8>) {
        JsStorage::put(self, &key, value)
    }

    fn delete(&self, key: String) {
        JsStorage::delete(self, &key)
    }

    fn keys(&self, prefix: String) -> Vec<String> {
        Array::from(&JsStorage::keys(self, &prefix)).iter().filter_map(|k| k.as_string()).collect()
    }
}

#[async_trait::async_trait(?Send)]
impl Transport for JsTransport {
    async fn send(&self, request: Request) -> Result<Response, TransportError> {
        let promise = JsTransport::send(self, request_to_js(&request)).map_err(|e| TransportError::Network(describe(&e)))?;
        let value = JsFuture::from(promise).await.map_err(|e| TransportError::Network(describe(&e)))?;
        response_from_js(&value).map_err(TransportError::Network)
    }
}

// ---- Plain objects ----

/// A plain object under construction.
struct Obj(Object);

impl Obj {
    fn new() -> Obj {
        Obj(Object::new())
    }

    fn set(self, name: &str, value: impl Into<JsValue>) -> Obj {
        Reflect::set(&self.0, &JsValue::from_str(name), &value.into()).expect("a plain object takes any property");
        self
    }

    /// `undefined` for `None`, like a missing optional field.
    fn opt(self, name: &str, value: Option<impl Into<JsValue>>) -> Obj {
        match value {
            Some(v) => self.set(name, v),
            None => self,
        }
    }

    fn id(self, name: &str, id: Uuid) -> Obj {
        self.set(name, id.to_string())
    }

    fn opt_id(self, name: &str, id: Option<Uuid>) -> Obj {
        self.opt(name, id.map(|i| i.to_string()))
    }

    fn ms(self, name: &str, ms: i64) -> Obj {
        self.set(name, ms as f64)
    }

    fn ids(self, name: &str, ids: &[Uuid]) -> Obj {
        self.set(name, ids.iter().map(|i| JsValue::from_str(&i.to_string())).collect::<Array>())
    }

    fn strings(self, name: &str, values: &[String]) -> Obj {
        self.set(name, values.iter().map(|s| JsValue::from_str(s)).collect::<Array>())
    }

    fn done(self) -> JsValue {
        self.0.into()
    }
}

/// A property of a plain object the shell handed over.
fn prop(value: &JsValue, name: &str) -> Result<JsValue, String> {
    Reflect::get(value, &JsValue::from_str(name)).map_err(|_| format!("{name}: not an object"))
}

fn string_prop(value: &JsValue, name: &str) -> Result<String, String> {
    prop(value, name)?.as_string().ok_or_else(|| format!("{name}: not a string"))
}

/// What a JavaScript error says.
fn describe(e: &JsValue) -> String {
    if let Some(error) = e.dyn_ref::<js_sys::Error>() {
        return String::from(error.message());
    }
    e.as_string().unwrap_or_else(|| format!("{e:?}"))
}

fn headers_to_js(headers: &[Header]) -> Array {
    headers.iter().map(|h| Obj::new().set("name", h.name.as_str()).set("value", h.value.as_str()).done()).collect()
}

fn request_to_js(r: &Request) -> JsValue {
    Obj::new().set("method", r.method.as_str()).set("url", r.url.as_str()).set("headers", headers_to_js(&r.headers)).set("body", Uint8Array::from(r.body.as_slice())).done()
}

fn response_from_js(v: &JsValue) -> Result<Response, String> {
    let status = prop(v, "status")?.as_f64().ok_or("status: not a number")?;
    if !(0.0..=65535.0).contains(&status) || status.fract() != 0.0 {
        return Err("status: not a status code".to_owned());
    }
    let headers = Array::from(&prop(v, "headers")?)
        .iter()
        .map(|h| Ok(Header { name: string_prop(&h, "name")?.to_ascii_lowercase(), value: string_prop(&h, "value")? }))
        .collect::<Result<Vec<_>, String>>()?;
    let body = prop(v, "body")?;
    let body = body.dyn_ref::<Uint8Array>().ok_or("body: not a Uint8Array")?.to_vec();
    Ok(Response { status: status as u16, headers, body })
}

fn identity_to_js(i: &Identity) -> JsValue {
    Obj::new().set("id", i.id.as_str()).opt("email", i.email.as_deref()).done()
}

fn login_start_to_js(s: &LoginStart) -> JsValue {
    Obj::new().set("flow_id", s.flow_id.as_str()).set("browser_url", s.browser_url.as_str()).set("exchange_code", s.exchange_code.as_str()).done()
}

fn login_start_from_js(v: &JsValue) -> Result<LoginStart, JsValue> {
    let read = |name| string_prop(v, name).map_err(|m| invalid(&format!("login start: {m}")));
    Ok(LoginStart { flow_id: read("flow_id")?, browser_url: read("browser_url")?, exchange_code: read("exchange_code")? })
}

fn group_to_js(g: &GroupView) -> JsValue {
    Obj::new().id("id", g.id).opt_id("parent_group_id", g.parent_group_id).set("holds_keys", g.holds_keys).set("phase", g.phase.as_str()).set("role", g.role.as_str()).done()
}

fn membership_to_js(m: &Membership) -> JsValue {
    Obj::new().id("id", m.id).id("group_id", m.group_id).id("user_id", m.user_id).set("role", m.role.as_str()).ms("joined_at_ms", m.joined_at_ms).done()
}

fn device_to_js(d: &DeviceView) -> JsValue {
    Obj::new().id("device_id", d.device_id).id("user_id", d.user_id).set("platform", d.platform.as_str()).set("fingerprint", d.fingerprint.as_str()).set("this_device", d.this_device).done()
}

fn join_to_js(j: &JoinResult) -> JsValue {
    Obj::new().id("group_id", j.group_id).id("request_id", j.request_id).done()
}

fn pending_to_js(p: &PendingRequestView) -> JsValue {
    Obj::new()
        .id("request_id", p.request_id)
        .id("group_id", p.group_id)
        .id("device_id", p.device_id)
        .id("user_id", p.user_id)
        .set("platform", p.platform.as_str())
        .set("fingerprint", p.fingerprint.as_str())
        .opt("invite_verified", p.invite_verified)
        .ms("created_at_ms", p.created_at_ms)
        .set("needs_pairing", p.needs_pairing)
        .done()
}

fn report_to_js(r: &SyncReport) -> Result<JsValue, JsValue> {
    let invalid: Array = r.invalid.iter().map(|w| Obj::new().id("group_id", w.group_id).id("object_id", w.object_id).set("reason", w.reason.as_str()).done()).collect();
    let pins: Array = r.pin_alerts.iter().map(|p| Obj::new().id("device_id", p.device_id).set("pinned", p.pinned.as_str()).set("offered", p.offered.as_str()).done()).collect();
    let dropped: Array = r.edits_dropped.iter().map(|d| Obj::new().id("group_id", d.group_id).id("object_id", d.object_id).done()).collect();
    let gone: Array = r.groups_gone.iter().map(|g| Obj::new().id("group_id", g.group_id).set("deleted", g.deleted).done()).collect();
    let swept: Array = r.retention_swept.iter().map(|w| Obj::new().id("group_id", w.group_id).set("messages", f64::from(w.messages)).done()).collect();
    let refused = Array::new();
    for w in &r.writes_refused {
        let body = w.body.as_ref().map(serialize).transpose()?;
        refused.push(&Obj::new().id("group_id", w.group_id).id("object_id", w.object_id).set("write", w.write.as_str()).set("reason", w.reason.as_str()).opt("body", body).opt("text", w.text.as_deref()).done());
    }
    let wanted = Array::new();
    for w in &r.files_wanted {
        wanted.push(&Obj::new().id("group_id", w.group_id).id("object_id", w.object_id).set("file", serialize(&w.file)?).done());
    }
    let answered: Array = r.files_answered.iter().map(|a| Obj::new().id("group_id", a.group_id).id("object_id", a.object_id).set("restored", a.restored).done()).collect();
    let failures: Array = r.failures.iter().map(failure_to_js).collect();
    Ok(Obj::new()
        .ids("changed", &r.changed)
        .ids("keys_received", &r.keys_received)
        .ids("started_over", &r.started_over)
        .set("invalid", invalid)
        .set("pin_alerts", pins)
        .strings("failed", &r.failed)
        .set("failures", failures)
        .set("history_served", f64::from(r.history_served))
        .set("edits_dropped", dropped)
        .set("retention_swept", swept)
        .set("groups_gone", gone)
        .set("writes_refused", refused)
        .set("files_wanted", wanted)
        .set("files_answered", answered)
        .ids("keys_rotated", &r.keys_rotated)
        .set("files_uploaded", f64::from(r.files_uploaded))
        .ids("sharing_ended", &r.sharing_ended)
        .done())
}

fn failure_to_js(f: &SyncFailure) -> JsValue {
    use crate::facade::SyncFailureKind;
    let o = Obj::new().opt_id("group_id", f.group_id);
    match &f.kind {
        SyncFailureKind::Unreachable => o.set("kind", "unreachable"),
        SyncFailureKind::ServerFailed { detail } => o.set("kind", "server_failed").set("detail", detail.as_str()),
        SyncFailureKind::Refused { code, detail } => o.set("kind", "refused").set("code", code.as_str()).set("detail", detail.as_str()),
        SyncFailureKind::NoKey => o.set("kind", "no_key"),
        SyncFailureKind::Other { detail } => o.set("kind", "other").set("detail", detail.as_str()),
    }
    .done()
}

fn note_session_to_js(n: &NoteSession) -> JsValue {
    Obj::new().id("session_id", n.session_id).set("text", n.text.as_str()).set("saved", n.saved).set("merged", n.merged).done()
}

fn export_to_js(e: &crate::export::ExportBundle) -> JsValue {
    Obj::new().set("file_name", e.file_name.as_str()).set("mime_type", e.mime_type.as_str()).set("bytes", Uint8Array::from(e.bytes.as_slice())).set("groups", f64::from(e.groups)).set("objects", f64::from(e.objects)).done()
}

fn list<T>(items: &[T], one: impl Fn(&T) -> JsValue) -> JsValue {
    items.iter().map(one).collect::<Array>().into()
}

// ---- Errors ----

/// A failure as the shell catches it: an `Error` with the message, a
/// `kind` naming the variant and, for the server's refusals, its `code`.
fn js_error(e: CoreError) -> JsValue {
    let code = match &e {
        CoreError::Api { code, .. } => Some(code.clone()),
        _ => None,
    };
    core_error(e.kind(), code, &e.to_string())
}

fn core_error(kind: &str, code: Option<String>, message: &str) -> JsValue {
    let error = js_sys::Error::new(message);
    error.set_name("CoreError");
    Reflect::set(&error, &JsValue::from_str("kind"), &JsValue::from_str(kind)).expect("an Error takes a property");
    if let Some(code) = code {
        Reflect::set(&error, &JsValue::from_str("code"), &JsValue::from_str(&code)).expect("an Error takes a property");
    }
    error.into()
}

/// A refused scan as the shell catches it: an `Error` named
/// `PairingError` with its `kind`; a failed approval is a `CoreError`.
fn pairing_error(e: crate::pairing::PairingError) -> JsValue {
    use crate::pairing::PairingError;
    let message = e.to_string();
    let (kind, device_id, fingerprints) = match e {
        PairingError::NotACode => ("not_a_code", None, None),
        PairingError::NoRequest { device_id } => ("no_request", Some(device_id), None),
        PairingError::Mismatch { device_id, shown, offered } => ("mismatch", Some(device_id), Some((shown, offered))),
        PairingError::Failed { kind, code, detail } => return core_error(&kind, code, &detail),
    };
    let error = js_sys::Error::new(&message);
    error.set_name("PairingError");
    let set = |name: &str, value: &str| Reflect::set(&error, &JsValue::from_str(name), &JsValue::from_str(value)).expect("an Error takes a property");
    set("kind", kind);
    if let Some(device_id) = device_id {
        set("device_id", &device_id.to_string());
    }
    if let Some((shown, offered)) = fingerprints {
        set("shown", &shown);
        set("offered", &offered);
    }
    error.into()
}

/// A refused tap as the shell catches it: an `Error` named
/// `ApprovalError` with its `kind`; a failed approval is a `CoreError`.
fn approval_error(e: crate::approval::ApprovalError) -> JsValue {
    use crate::approval::ApprovalError;
    let message = e.to_string();
    let (kind, device_id, fingerprints) = match e {
        ApprovalError::Gone => ("gone", None, None),
        ApprovalError::Changed { device_id, shown, offered } => ("changed", Some(device_id), Some((shown, offered))),
        ApprovalError::NeedsPairing { device_id } => ("needs_pairing", Some(device_id), None),
        ApprovalError::Failed { kind, code, detail } => return core_error(&kind, code, &detail),
    };
    let error = js_sys::Error::new(&message);
    error.set_name("ApprovalError");
    let set = |name: &str, value: &str| Reflect::set(&error, &JsValue::from_str(name), &JsValue::from_str(value)).expect("an Error takes a property");
    set("kind", kind);
    if let Some(device_id) = device_id {
        set("device_id", &device_id.to_string());
    }
    if let Some((shown, offered)) = fingerprints {
        set("shown", &shown);
        set("offered", &offered);
    }
    error.into()
}

fn invalid(reason: &str) -> JsValue {
    js_error(CoreError::Invalid { reason: reason.to_owned() })
}

/// An id from its text.
fn id(s: &str, what: &str) -> Result<Uuid, JsValue> {
    s.parse().map_err(|_| invalid(&format!("{what}: not an id")))
}

fn opt_id(s: Option<String>, what: &str) -> Result<Option<Uuid>, JsValue> {
    s.map(|s| id(&s, what)).transpose()
}

/// A value the core answers with, as a plain object through serde.
fn serialize<T: serde::Serialize>(value: &T) -> Result<JsValue, JsValue> {
    serde_wasm_bindgen::to_value(value).map_err(|e| invalid(&e.to_string()))
}

fn deserialize<T: serde::de::DeserializeOwned>(value: JsValue, what: &str) -> Result<T, JsValue> {
    serde_wasm_bindgen::from_value(value).map_err(|e| invalid(&format!("{what}: {e}")))
}

fn done() -> JsValue {
    JsValue::UNDEFINED
}

// ---- Core ----

/// The core as the web client holds it. Every method but the id
/// derivations returns a Promise; a failure rejects it with a `CoreError`.
#[wasm_bindgen(js_name = Core)]
pub struct WasmCore {
    inner: Arc<Core>,
}

#[wasm_bindgen(js_class = Core)]
impl WasmCore {
    /// Opens the core over the shell's seams and the deployment's origin
    /// (`window.location.origin`). The device id is minted on first use
    /// and kept in the secrets; a kept session token is sent until it is
    /// refused.
    #[wasm_bindgen(constructor)]
    pub fn new(transport: JsTransport, storage: JsStorage, secrets: JsSecrets, device_key: JsDeviceKey, random: JsRandom, clock: JsClock, base_url: String) -> WasmCore {
        let transport: Arc<dyn Transport> = Arc::new(transport);
        let storage: Arc<dyn Storage> = Arc::new(storage);
        let secrets: Arc<dyn Secrets> = Arc::new(secrets);
        let device_key: Arc<dyn DeviceKey> = Arc::new(device_key);
        let random: Arc<dyn Random> = Arc::new(random);
        let clock: Arc<dyn Clock> = Arc::new(clock);
        WasmCore { inner: Core::new(transport, storage, secrets, device_key, random, clock, base_url) }
    }

    /// This device's id.
    #[wasm_bindgen(js_name = deviceId, unchecked_return_type = "string")]
    pub async fn device_id(&self) -> JsValue {
        JsValue::from_str(&self.inner.device_id().await.to_string())
    }

    /// This device's fingerprint, what the approver reads off its screen.
    #[wasm_bindgen(unchecked_return_type = "string")]
    pub async fn fingerprint(&self) -> JsValue {
        JsValue::from_str(&self.inner.fingerprint().await)
    }

    /// The signed-in user, once known.
    #[wasm_bindgen(js_name = userId, unchecked_return_type = "string | undefined")]
    pub async fn user_id(&self) -> JsValue {
        self.inner.user_id().await.map_or(JsValue::UNDEFINED, |u| JsValue::from_str(&u.to_string()))
    }

    // ---- Signing in ----

    /// Keeps a session token, or forgets it with `undefined`. The browser's
    /// session is a cookie: the web shell keeps a marker its transport
    /// recognises, so the core asks whoami and the cookie answers.
    #[wasm_bindgen(js_name = setSessionToken)]
    pub async fn set_session_token(&self, token: Option<String>) {
        self.inner.set_session_token(token).await
    }

    /// Who the kept session signs in as, if it still does.
    #[wasm_bindgen(js_name = restoreSession, unchecked_return_type = "Identity | undefined")]
    pub async fn restore_session(&self) -> Result<JsValue, JsValue> {
        Ok(self.inner.restore_session().await.map_err(js_error)?.map_or(JsValue::UNDEFINED, |i| identity_to_js(&i)))
    }

    /// Who the kept session signs in as: from the server when it answers,
    /// otherwise who it last said, `fresh` saying which, so the page opens
    /// on what the browser holds without a network. Undefined when there
    /// is no session or the server says it is over (which signs out).
    #[wasm_bindgen(js_name = knownSession, unchecked_return_type = "KnownSession | undefined")]
    pub async fn known_session(&self) -> Result<JsValue, JsValue> {
        Ok(match self.inner.known_session().await.map_err(js_error)? {
            Some(known) => Obj::new().set("identity", identity_to_js(&known.identity)).set("fresh", known.fresh).done(),
            None => JsValue::UNDEFINED,
        })
    }

    /// Starts a native sign-in that returns to `returnTo` (the phones'
    /// flow; the browser is sent to Kratos's `/self-service/login/browser`).
    #[wasm_bindgen(js_name = startLogin, unchecked_return_type = "LoginStart")]
    pub async fn start_login(&self, return_to: String) -> Result<JsValue, JsValue> {
        Ok(login_start_to_js(&self.inner.start_login(return_to).await.map_err(js_error)?))
    }

    /// The browser came back with `code`: the session is kept and the
    /// identity known.
    #[wasm_bindgen(js_name = finishLogin, unchecked_return_type = "Identity")]
    pub async fn finish_login(&self, #[wasm_bindgen(unchecked_param_type = "LoginStart")] start: JsValue, code: String) -> Result<JsValue, JsValue> {
        let start = login_start_from_js(&start)?;
        Ok(identity_to_js(&self.inner.finish_login(start, code).await.map_err(js_error)?))
    }

    /// Ends the session.
    #[wasm_bindgen(unchecked_return_type = "undefined")]
    pub async fn logout(&self) -> Result<JsValue, JsValue> {
        self.inner.logout().await.map_err(js_error)?;
        Ok(done())
    }

    /// Registers this device with its public key (`web`). A repeat refreshes.
    #[wasm_bindgen(js_name = registerDevice, unchecked_return_type = "undefined")]
    pub async fn register_device(&self, platform: String) -> Result<JsValue, JsValue> {
        self.inner.register_device(platform).await.map_err(js_error)?;
        Ok(done())
    }

    /// Hands the server the push token (`apns` or `fcm`); empty clears.
    #[wasm_bindgen(js_name = setPushToken, unchecked_return_type = "undefined")]
    pub async fn set_push_token(&self, provider: String, token: String) -> Result<JsValue, JsValue> {
        self.inner.set_push_token(provider, token).await.map_err(js_error)?;
        Ok(done())
    }

    // ---- Groups ----

    /// The groups the user is in, with whether this device can read them.
    #[wasm_bindgen(js_name = listGroups, unchecked_return_type = "GroupView[]")]
    pub async fn list_groups(&self) -> Result<JsValue, JsValue> {
        Ok(list(&self.inner.list_groups().await.map_err(js_error)?, group_to_js))
    }

    /// The groups the user is in, from the server when it answers and
    /// otherwise as it last listed them, `fresh` saying which: the
    /// caller's role in each is there without a network.
    #[wasm_bindgen(js_name = knownGroups, unchecked_return_type = "KnownGroups")]
    pub async fn known_groups(&self) -> Result<JsValue, JsValue> {
        let known = self.inner.known_groups().await.map_err(js_error)?;
        Ok(Obj::new().set("groups", list(&known.groups, group_to_js)).set("fresh", known.fresh).done())
    }

    /// A group's members, from the server when it answers and otherwise
    /// as it last listed them to this device, `fresh` saying which.
    #[wasm_bindgen(js_name = knownMembers, unchecked_return_type = "KnownMembers")]
    pub async fn known_members(&self, group_id: String) -> Result<JsValue, JsValue> {
        let known = self.inner.known_members(id(&group_id, "groupId")?).await.map_err(js_error)?;
        Ok(Obj::new().set("members", list(&known.members, membership_to_js)).set("fresh", known.fresh).done())
    }

    /// A new group, or a subgroup of `parentGroupId`: created on the
    /// server, its first key minted here. The profile is the shell's first
    /// object in it. Answers the group's id.
    #[wasm_bindgen(js_name = createGroup, unchecked_return_type = "string")]
    pub async fn create_group(&self, parent_group_id: Option<String>) -> Result<JsValue, JsValue> {
        let parent = opt_id(parent_group_id, "parentGroupId")?;
        Ok(JsValue::from_str(&self.inner.create_group(parent).await.map_err(js_error)?.to_string()))
    }

    /// The group's members.
    #[wasm_bindgen(js_name = listMembers, unchecked_return_type = "Membership[]")]
    pub async fn list_members(&self, group_id: String) -> Result<JsValue, JsValue> {
        Ok(list(&self.inner.list_members(id(&group_id, "groupId")?).await.map_err(js_error)?, membership_to_js))
    }

    /// Removes a member; the holders rotate at their next sync.
    #[wasm_bindgen(js_name = removeMember, unchecked_return_type = "undefined")]
    pub async fn remove_member(&self, group_id: String, user_id: String) -> Result<JsValue, JsValue> {
        self.inner.remove_member(id(&group_id, "groupId")?, id(&user_id, "userId")?).await.map_err(js_error)?;
        Ok(done())
    }

    /// Changes a member's role (`admin`, `member`, `viewer`).
    #[wasm_bindgen(js_name = setMemberRole, unchecked_return_type = "undefined")]
    pub async fn set_member_role(&self, group_id: String, user_id: String, role: String) -> Result<JsValue, JsValue> {
        self.inner.set_member_role(id(&group_id, "groupId")?, id(&user_id, "userId")?, role).await.map_err(js_error)?;
        Ok(done())
    }

    /// Leaves a group and forgets it.
    #[wasm_bindgen(js_name = leaveGroup, unchecked_return_type = "undefined")]
    pub async fn leave_group(&self, group_id: String) -> Result<JsValue, JsValue> {
        self.inner.leave_group(id(&group_id, "groupId")?).await.map_err(js_error)?;
        Ok(done())
    }

    /// Drops what this device holds of a group that is not the user's any
    /// more (`SyncReport.groups_gone`). Only this device; `forbidden` for a
    /// group the last sync did not find gone.
    #[wasm_bindgen(js_name = forgetGroup, unchecked_return_type = "undefined")]
    pub async fn forget_group(&self, group_id: String) -> Result<JsValue, JsValue> {
        self.inner.forget_group(id(&group_id, "groupId")?).await.map_err(js_error)?;
        Ok(done())
    }

    /// Adds a member of the parent group to a subgroup, as `member` or
    /// `viewer`, without an invite. Their devices that hold the parent's
    /// key get the subgroup's keys without anyone approving: at once when
    /// this device made the subgroup, otherwise after their next sync and
    /// a holder's.
    #[wasm_bindgen(js_name = addMember, unchecked_return_type = "Membership")]
    pub async fn add_member(&self, group_id: String, user_id: String, role: String) -> Result<JsValue, JsValue> {
        Ok(membership_to_js(&self.inner.add_member(id(&group_id, "groupId")?, id(&user_id, "userId")?, role).await.map_err(js_error)?))
    }

    /// Deletes a group and its subgroups for everyone, an admin's call;
    /// this device forgets them at once.
    #[wasm_bindgen(js_name = deleteGroup, unchecked_return_type = "undefined")]
    pub async fn delete_group(&self, group_id: String) -> Result<JsValue, JsValue> {
        self.inner.delete_group(id(&group_id, "groupId")?).await.map_err(js_error)?;
        Ok(done())
    }

    /// The devices that hold a key of the group, with their fingerprints.
    #[wasm_bindgen(js_name = listDevices, unchecked_return_type = "DeviceView[]")]
    pub async fn list_devices(&self, group_id: String) -> Result<JsValue, JsValue> {
        Ok(list(&self.inner.list_devices(id(&group_id, "groupId")?).await.map_err(js_error)?, device_to_js))
    }

    /// Removes one of the signed-in user's devices from the server.
    /// Answers the groups whose keys it held and this device can rotate
    /// (`rotateKeys`). Removing this very device (a browser that is not
    /// remembered, before it signs out) makes it forget every group and
    /// key; the answer is empty then.
    #[wasm_bindgen(js_name = removeDevice, unchecked_return_type = "string[]")]
    pub async fn remove_device(&self, device_id: String) -> Result<JsValue, JsValue> {
        let groups = self.inner.remove_device(id(&device_id, "deviceId")?).await.map_err(js_error)?;
        Ok(groups.iter().map(|g| JsValue::from_str(&g.to_string())).collect::<Array>().into())
    }

    /// Deletes the signed-in user's account for good; answers the id of
    /// the purge that does it. This device forgets every group and key and
    /// is signed out.
    #[wasm_bindgen(js_name = deleteAccount, unchecked_return_type = "string")]
    pub async fn delete_account(&self) -> Result<JsValue, JsValue> {
        Ok(JsValue::from_str(&self.inner.delete_account().await.map_err(js_error)?))
    }

    /// An invite link (`/join/<code>#<secret>`, to be prefixed with the
    /// origin). `expiresAtMs` 0 never expires, `maxUses` 0 is unbounded.
    #[wasm_bindgen(js_name = createInvite, unchecked_return_type = "string")]
    pub async fn create_invite(&self, group_id: String, role: String, expires_at_ms: f64, max_uses: i32) -> Result<JsValue, JsValue> {
        Ok(JsValue::from_str(&self.inner.create_invite(id(&group_id, "groupId")?, role, expires_at_ms as i64, max_uses).await.map_err(js_error)?))
    }

    /// Joins through a link, with or without its origin: accepts the invite
    /// and asks the holders for the keys with the invite's tag.
    #[wasm_bindgen(unchecked_return_type = "JoinResult")]
    pub async fn join(&self, link: String) -> Result<JsValue, JsValue> {
        Ok(join_to_js(&self.inner.join(link).await.map_err(js_error)?))
    }

    /// The key requests this device may approve, every one of them a
    /// person's to decide; `needs_pairing` says which a tap cannot.
    #[wasm_bindgen(js_name = pendingKeyRequests, unchecked_return_type = "PendingRequestView[]")]
    pub async fn pending_key_requests(&self) -> Result<JsValue, JsValue> {
        Ok(list(&self.inner.pending_key_requests().await.map_err(js_error)?, pending_to_js))
    }

    /// Approves a request as the screen showed it: the `device_id`,
    /// `fingerprint` and `invite_verified` of its `PendingRequestView`,
    /// handed back. Rejects with an `ApprovalError` when the request is
    /// gone, when the server now offers another device, key or invite
    /// under it, or when nothing is shared with the asking device that
    /// its keys could be sealed under (`needs_pairing`: use
    /// `approvePairing`); with a `CoreError` when approving itself failed.
    #[wasm_bindgen(js_name = approveKeyRequest, unchecked_return_type = "undefined")]
    pub async fn approve_key_request(&self, request_id: String, device_id: String, fingerprint: String, invite_verified: Option<bool>) -> Result<JsValue, JsValue> {
        self.inner.approve_key_request(id(&request_id, "requestId")?, id(&device_id, "deviceId")?, fingerprint, invite_verified).await.map_err(approval_error)?;
        Ok(done())
    }

    /// Mints the next key generation for the group (after a removal); a
    /// `CoreError` when it could not be published and none was adopted.
    #[wasm_bindgen(js_name = rotateKeys, unchecked_return_type = "undefined")]
    pub async fn rotate_keys(&self, group_id: String) -> Result<JsValue, JsValue> {
        self.inner.rotate_keys(id(&group_id, "groupId")?).await.map_err(js_error)?;
        Ok(done())
    }

    // ---- Sync ----

    /// The `history_ready` wake-up's payload; call `sync` after it.
    #[wasm_bindgen(js_name = historyReady, unchecked_return_type = "undefined")]
    pub async fn history_ready(&self, request_id: String, through_seq: f64, complete: bool) -> Result<JsValue, JsValue> {
        self.inner.history_ready(id(&request_id, "requestId")?, through_seq as i64, complete).await;
        Ok(done())
    }

    /// One sync of everything: keys received, every held group pulled,
    /// acked and pushed, history served, keys asked for where the user is
    /// a member and the device holds none.
    #[wasm_bindgen(unchecked_return_type = "SyncReport")]
    pub async fn sync(&self) -> Result<JsValue, JsValue> {
        report_to_js(&self.inner.sync().await.map_err(js_error)?)
    }

    // ---- Objects ----

    /// Every live object of a group this device can read, in id order.
    #[wasm_bindgen(js_name = listObjects, unchecked_return_type = "ObjectView[]")]
    pub async fn list_objects(&self, group_id: String) -> Result<JsValue, JsValue> {
        serialize(&self.inner.list_objects(id(&group_id, "groupId")?).await)
    }

    /// The live objects of the types named (as `ObjectBody` has them;
    /// none is every type) and, with `parentId`, under that parent: one
    /// section's objects, without opening the rest of the group.
    #[wasm_bindgen(js_name = listObjectsOf, unchecked_return_type = "ObjectView[]")]
    pub async fn list_objects_of(&self, group_id: String, #[wasm_bindgen(unchecked_param_type = "ObjectTypeName[] | undefined")] object_types: JsValue, parent_id: Option<String>) -> Result<JsValue, JsValue> {
        let object_types: Vec<String> = if object_types.is_undefined() || object_types.is_null() { Vec::new() } else { deserialize(object_types, "objectTypes")? };
        serialize(&self.inner.list_objects_of(id(&group_id, "groupId")?, object_types, opt_id(parent_id, "parentId")?).await.map_err(js_error)?)
    }

    /// One object, if held and readable.
    #[wasm_bindgen(js_name = readObject, unchecked_return_type = "ObjectView | undefined")]
    pub async fn read_object(&self, group_id: String, object_id: String) -> Result<JsValue, JsValue> {
        match self.inner.read_object(id(&group_id, "groupId")?, id(&object_id, "objectId")?).await {
            Some(view) => serialize(&view),
            None => Ok(JsValue::UNDEFINED),
        }
    }

    /// A new object by the signed-in user, pushed at the next sync; answers
    /// its id. A per-user singleton (a reaction, a vote) and a group
    /// singleton (the profile) get their derived id.
    #[wasm_bindgen(js_name = createObject, unchecked_return_type = "string")]
    pub async fn create_object(&self, group_id: String, parent_id: Option<String>, #[wasm_bindgen(unchecked_param_type = "ObjectBody")] body: JsValue) -> Result<JsValue, JsValue> {
        let body = deserialize(body, "body")?;
        let created = self.inner.create_object(id(&group_id, "groupId")?, opt_id(parent_id, "parentId")?, body).await.map_err(js_error)?;
        Ok(JsValue::from_str(&created.to_string()))
    }

    /// A new object with a chosen id (the general expense pool).
    #[wasm_bindgen(js_name = createObjectWithId, unchecked_return_type = "undefined")]
    pub async fn create_object_with_id(&self, group_id: String, object_id: String, parent_id: Option<String>, #[wasm_bindgen(unchecked_param_type = "ObjectBody")] body: JsValue) -> Result<JsValue, JsValue> {
        let body = deserialize(body, "body")?;
        self.inner.create_object_with_id(id(&group_id, "groupId")?, id(&object_id, "objectId")?, opt_id(parent_id, "parentId")?, body).await.map_err(js_error)?;
        Ok(done())
    }

    /// Replaces an object's body; the common fields stay, the edit time
    /// moves.
    #[wasm_bindgen(js_name = editObject, unchecked_return_type = "undefined")]
    pub async fn edit_object(&self, group_id: String, object_id: String, #[wasm_bindgen(unchecked_param_type = "ObjectBody")] body: JsValue) -> Result<JsValue, JsValue> {
        let body = deserialize(body, "body")?;
        self.inner.edit_object(id(&group_id, "groupId")?, id(&object_id, "objectId")?, body).await.map_err(js_error)?;
        Ok(done())
    }

    /// Deletes an object and the children this device holds.
    #[wasm_bindgen(js_name = deleteObject, unchecked_return_type = "undefined")]
    pub async fn delete_object(&self, group_id: String, object_id: String) -> Result<JsValue, JsValue> {
        self.inner.delete_object(id(&group_id, "groupId")?, id(&object_id, "objectId")?).await.map_err(js_error)?;
        Ok(done())
    }

    /// The group profile's id.
    #[wasm_bindgen(js_name = groupProfileId)]
    pub fn group_profile_id(&self, group_id: String) -> Result<String, JsValue> {
        Ok(self.inner.group_profile_id(id(&group_id, "groupId")?).to_string())
    }

    /// A member profile's id.
    #[wasm_bindgen(js_name = memberProfileId)]
    pub fn member_profile_id(&self, group_id: String, user_id: String) -> Result<String, JsValue> {
        Ok(self.inner.member_profile_id(id(&group_id, "groupId")?, id(&user_id, "userId")?).to_string())
    }

    /// The general expense pool's id.
    #[wasm_bindgen(js_name = generalPoolId)]
    pub fn general_pool_id(&self, group_id: String) -> Result<String, JsValue> {
        Ok(self.inner.general_pool_id(id(&group_id, "groupId")?).to_string())
    }

    /// Makes sure the group's general expense pool exists, written with
    /// the title "General" when this device holds none, and answers its
    /// id: what a shell calls before it writes into the general pool.
    #[wasm_bindgen(js_name = ensureGeneralPool, unchecked_return_type = "string")]
    pub async fn ensure_general_pool(&self, group_id: String) -> Result<JsValue, JsValue> {
        Ok(JsValue::from_str(&self.inner.ensure_general_pool(id(&group_id, "groupId")?).await.map_err(js_error)?.to_string()))
    }

    // ---- The derivations ----

    /// A group's timeline, newest first: posts with their photos, comments
    /// and reactions, interleaved with everything else folded per author,
    /// kind and parent within an hour; a subgroup's entries come with its
    /// parent's. `kinds` keeps only those kinds (none is every kind);
    /// `offset` and `limit` page (a `limit` of 0 or none is all).
    #[wasm_bindgen(unchecked_return_type = "TimelineEntry[]")]
    pub async fn timeline(&self, group_id: String, #[wasm_bindgen(unchecked_param_type = "TimelineKind[] | undefined")] kinds: JsValue, offset: Option<u32>, limit: Option<u32>) -> Result<JsValue, JsValue> {
        let kinds = if kinds.is_undefined() || kinds.is_null() { Vec::new() } else { deserialize(kinds, "kinds")? };
        serialize(&self.inner.timeline(id(&group_id, "groupId")?, kinds, offset.unwrap_or(0), limit.unwrap_or(0)).await)
    }

    /// A group's calendar over a range: events and member birthdays,
    /// `yearly` expanded, by start. `firstDay` and `lastDay` are the local
    /// days shown (`YYYY-MM-DD`, inclusive: all-day entries are matched
    /// against them); `fromMs` and `toMs` the instants those days begin
    /// and end at here (`toMs` exclusive: timed entries are matched
    /// against them).
    #[wasm_bindgen(unchecked_return_type = "CalendarEntry[]")]
    pub async fn calendar(&self, group_id: String, first_day: String, last_day: String, from_ms: f64, to_ms: f64) -> Result<JsValue, JsValue> {
        serialize(&self.inner.calendar(id(&group_id, "groupId")?, first_day, last_day, from_ms as i64, to_ms as i64).await.map_err(js_error)?)
    }

    /// Every expense pool of a group with its balances per currency, the
    /// payments that would settle it and whether it may be archived: the
    /// general pool first, then the open pools, then the archived ones.
    #[wasm_bindgen(js_name = poolBalances, unchecked_return_type = "PoolBalances[]")]
    pub async fn pool_balances(&self, group_id: String) -> Result<JsValue, JsValue> {
        serialize(&self.inner.pool_balances(id(&group_id, "groupId")?).await)
    }

    /// One pool's balances; undefined when the device holds no such pool.
    #[wasm_bindgen(unchecked_return_type = "PoolBalances | undefined")]
    pub async fn balances(&self, group_id: String, pool_id: String) -> Result<JsValue, JsValue> {
        match self.inner.balances(id(&group_id, "groupId")?, id(&pool_id, "poolId")?).await {
            Some(found) => serialize(&found),
            None => Ok(JsValue::UNDEFINED),
        }
    }

    /// What each participant bears of an expense the device holds, in the
    /// order of its participants; `splitExpense` answers the same for an
    /// expense that is still a form.
    #[wasm_bindgen(js_name = expenseShares, unchecked_return_type = "ExpenseShare[]")]
    pub async fn expense_shares(&self, group_id: String, expense_id: String) -> Result<JsValue, JsValue> {
        serialize(&self.inner.expense_shares(id(&group_id, "groupId")?, id(&expense_id, "expenseId")?).await)
    }

    /// A poll's tally: its options in order with who said yes and maybe
    /// and one's own answer, the options in the lead, whether it has
    /// closed; undefined when the device holds no such poll.
    #[wasm_bindgen(js_name = pollTally, unchecked_return_type = "PollTally | undefined")]
    pub async fn poll_tally(&self, group_id: String, poll_id: String) -> Result<JsValue, JsValue> {
        match self.inner.poll_tally(id(&group_id, "groupId")?, id(&poll_id, "pollId")?).await {
            Some(found) => serialize(&found),
            None => Ok(JsValue::UNDEFINED),
        }
    }

    /// What changed in a group since this device last looked, per section
    /// of the group's screen. The markers are this device's own.
    #[wasm_bindgen(unchecked_return_type = "GroupUnread")]
    pub async fn unread(&self, group_id: String) -> Result<JsValue, JsValue> {
        serialize(&self.inner.unread(id(&group_id, "groupId")?).await)
    }

    /// The unread counts of every group this device holds rows of: what
    /// the groups list shows beside each.
    #[wasm_bindgen(js_name = unreadCounts, unchecked_return_type = "GroupUnread[]")]
    pub async fn unread_counts(&self) -> Result<JsValue, JsValue> {
        serialize(&self.inner.unread_counts().await)
    }

    /// Marks a section of a group seen, or with no section the whole group.
    #[wasm_bindgen(js_name = markSeen, unchecked_return_type = "undefined")]
    pub async fn mark_seen(&self, group_id: String, #[wasm_bindgen(unchecked_param_type = "GroupSection | undefined")] section: JsValue) -> Result<JsValue, JsValue> {
        let section = if section.is_undefined() || section.is_null() { None } else { Some(deserialize(section, "section")?) };
        self.inner.mark_seen(id(&group_id, "groupId")?, section).await;
        Ok(done())
    }

    /// Everything this device holds of one group, as a ZIP archive a
    /// person can read without the app. Asks the server nothing.
    #[wasm_bindgen(js_name = exportGroup, unchecked_return_type = "ExportBundle")]
    pub async fn export_group(&self, group_id: String) -> Result<JsValue, JsValue> {
        Ok(export_to_js(&self.inner.export_group(id(&group_id, "groupId")?).await.map_err(js_error)?))
    }

    /// Everything this device holds, every group in one archive.
    #[wasm_bindgen(js_name = exportAll, unchecked_return_type = "ExportBundle")]
    pub async fn export_all(&self) -> Result<JsValue, JsValue> {
        Ok(export_to_js(&self.inner.export_all().await))
    }

    /// The positions to show on a group's map now: whose, where, how old
    /// and until when; never one past its end. The browser shows the
    /// members' positions and shares none (`08-map.md`, L8: a tab does not
    /// run in the background), so the sharing calls are the phones' only.
    #[wasm_bindgen(js_name = liveLocations, unchecked_return_type = "LiveLocation[]")]
    pub async fn live_locations(&self, group_id: String) -> Result<JsValue, JsValue> {
        serialize(&self.inner.live_locations(id(&group_id, "groupId")?).await)
    }

    // ---- Pairing ----

    /// What this device's pairing QR says: `deappje://pair/<device
    /// id>/<hash of its public key>/<its pairing secret>`, for the shell
    /// to draw. To be shown, not sent.
    #[wasm_bindgen(js_name = pairingCode, unchecked_return_type = "string")]
    pub async fn pairing_code(&self) -> JsValue {
        JsValue::from_str(&self.inner.pairing_code().await)
    }

    /// The holder's side of a scan: approves the open key requests of the
    /// device the scanned text names, when the key each carries hashes to
    /// what the text says, every wrap sealed under the secret the text
    /// carries. Rejects with a `PairingError` when the text is
    /// no code, the device has no request, or the server offers another
    /// key (nothing is approved then); with a `CoreError` when approving
    /// itself failed.
    #[wasm_bindgen(js_name = approvePairing, unchecked_return_type = "PendingRequestView[]")]
    pub async fn approve_pairing(&self, scanned: String) -> Result<JsValue, JsValue> {
        Ok(list(&self.inner.approve_pairing(scanned).await.map_err(pairing_error)?, pending_to_js))
    }

    // ---- Notes ----

    /// A note's body: its `note_update` children combined.
    #[wasm_bindgen(js_name = readNote, unchecked_return_type = "string")]
    pub async fn read_note(&self, group_id: String, note_id: String) -> Result<JsValue, JsValue> {
        Ok(JsValue::from_str(&self.inner.read_note(id(&group_id, "groupId")?, id(&note_id, "noteId")?).await.map_err(js_error)?))
    }

    /// Ends an editing session with the whole text: one `note_update`
    /// child when something changed. Answers whether one was written.
    #[wasm_bindgen(js_name = saveNote, unchecked_return_type = "boolean")]
    pub async fn save_note(&self, group_id: String, note_id: String, text: String) -> Result<JsValue, JsValue> {
        Ok(JsValue::from_bool(self.inner.save_note(id(&group_id, "groupId")?, id(&note_id, "noteId")?, text).await.map_err(js_error)?))
    }

    /// Opens a note for an editor that may stay open across syncs: its
    /// text now, and a session that remembers what that text stands on.
    #[wasm_bindgen(js_name = openNote, unchecked_return_type = "NoteSession")]
    pub async fn open_note(&self, group_id: String, note_id: String) -> Result<JsValue, JsValue> {
        Ok(note_session_to_js(&self.inner.open_note(id(&group_id, "groupId")?, id(&note_id, "noteId")?).await.map_err(js_error)?))
    }

    /// Saves what the editor holds as an update against what its session
    /// stands on, never against what a sync brought since. Answers the
    /// note as it is now as a session to continue from: show its `text`
    /// and hand its `session_id` to the next save. The session handed in
    /// stays good, standing on what it just saved: an editor whose person
    /// typed on while the call ran keeps it and saves again.
    #[wasm_bindgen(js_name = saveNoteSession, unchecked_return_type = "NoteSession")]
    pub async fn save_note_session(&self, session_id: String, text: String) -> Result<JsValue, JsValue> {
        Ok(note_session_to_js(&self.inner.save_note_session(id(&session_id, "sessionId")?, text).await.map_err(js_error)?))
    }

    /// Ends a note session.
    #[wasm_bindgen(js_name = closeNoteSession, unchecked_return_type = "undefined")]
    pub async fn close_note_session(&self, session_id: String) -> Result<JsValue, JsValue> {
        self.inner.close_note_session(id(&session_id, "sessionId")?).await;
        Ok(done())
    }

    // ---- Files ----

    /// Encrypts and uploads a file into an object's slot; the reference
    /// goes into the object's value (the shell edits the object with it).
    #[wasm_bindgen(js_name = uploadFile, unchecked_return_type = "FileRef")]
    pub async fn upload_file(&self, group_id: String, object_id: String, slot: String, bytes: Vec<u8>) -> Result<JsValue, JsValue> {
        serialize(&self.inner.upload_file(id(&group_id, "groupId")?, id(&object_id, "objectId")?, slot, bytes).await.map_err(js_error)?)
    }

    /// Attaches a file to an object with or without a network: seals it,
    /// answers its reference at once and keeps the sealed bytes for the
    /// next sync to upload. Until the file is in the bucket the write of
    /// the object that names it waits in the outbox, and `downloadFile`
    /// answers the file from the browser's storage.
    #[wasm_bindgen(js_name = attachFile, unchecked_return_type = "FileRef")]
    pub async fn attach_file(&self, group_id: String, object_id: String, slot: String, bytes: Vec<u8>) -> Result<JsValue, JsValue> {
        serialize(&self.inner.attach_file(id(&group_id, "groupId")?, id(&object_id, "objectId")?, slot, bytes).await.map_err(js_error)?)
    }

    /// Asks the group's other devices for an object's file, after
    /// `downloadFile` rejected with `not_found` (the bucket keeps a file
    /// for 28 days). True when holders were asked: a later sync names the
    /// object in `files_answered`. False when no other device holds the
    /// group.
    #[wasm_bindgen(js_name = requestFile, unchecked_return_type = "boolean")]
    pub async fn request_file(&self, group_id: String, object_id: String) -> Result<JsValue, JsValue> {
        Ok(JsValue::from_bool(self.inner.request_file(id(&group_id, "groupId")?, id(&object_id, "objectId")?).await.map_err(js_error)?))
    }

    /// Puts an object's file back into the bucket for the devices that
    /// asked (`files_wanted`): `bytes` are the file as `downloadFile`
    /// answered it. Rejects with `crypto` for bytes that are not that
    /// file. True when this device uploaded it and answered the requests;
    /// false when there was none to answer and nothing was sent.
    #[wasm_bindgen(js_name = supplyFile, unchecked_return_type = "boolean")]
    pub async fn supply_file(&self, group_id: String, object_id: String, bytes: Vec<u8>) -> Result<JsValue, JsValue> {
        Ok(JsValue::from_bool(self.inner.supply_file(id(&group_id, "groupId")?, id(&object_id, "objectId")?, bytes).await.map_err(js_error)?))
    }

    /// Downloads and decrypts a file of an object. Rejects with
    /// `not_found` when the bucket does not have the file, `unavailable`
    /// when it could not be reached.
    #[wasm_bindgen(js_name = downloadFile, unchecked_return_type = "Uint8Array")]
    pub async fn download_file(&self, group_id: String, object_id: String, #[wasm_bindgen(unchecked_param_type = "FileRef")] file: JsValue) -> Result<JsValue, JsValue> {
        let file = deserialize(file, "file")?;
        let bytes = self.inner.download_file(id(&group_id, "groupId")?, id(&object_id, "objectId")?, file).await.map_err(js_error)?;
        Ok(Uint8Array::from(bytes.as_slice()).into())
    }
}

// ---- Derivations that need no device ----

/// The shares of an expense as a form shows them before it is saved (the
/// `fields` of an `Expense` body): in the order of its participants, empty
/// while the expense breaks its invariants.
#[wasm_bindgen(js_name = splitExpense, unchecked_return_type = "ExpenseShare[]")]
pub fn split_expense(#[wasm_bindgen(unchecked_param_type = "Record<string, unknown>")] expense: JsValue) -> Result<JsValue, JsValue> {
    serialize(&crate::money::split_expense(deserialize(expense, "expense")?))
}

// ---- A device key in software ----

/// A device key held in software: the browser's key until the `DeviceKey`
/// seam can wait on WebCrypto. The 32 secret bytes are the shell's to keep
/// (in memory for the session, or in its storage when the browser is
/// remembered); the public half and the Diffie-Hellman step are the seam's
/// methods, so the object is handed to `Core` as its `DeviceKeySeam`.
#[wasm_bindgen(js_name = SoftwareDeviceKey)]
pub struct WasmSoftwareDeviceKey {
    inner: SoftwareDeviceKey,
}

#[wasm_bindgen(js_class = SoftwareDeviceKey)]
impl WasmSoftwareDeviceKey {
    /// A key from its 32 secret bytes.
    #[wasm_bindgen(constructor)]
    pub fn new(secret: &[u8]) -> Result<WasmSoftwareDeviceKey, JsValue> {
        let secret: [u8; 32] = secret.try_into().map_err(|_| invalid("a device key's secret is 32 bytes"))?;
        Ok(WasmSoftwareDeviceKey { inner: SoftwareDeviceKey::from_bytes(secret) })
    }

    /// The public half, 32 bytes.
    #[wasm_bindgen(js_name = publicKeyBytes)]
    pub fn public_key_bytes(&self) -> Vec<u8> {
        self.inner.public_key_bytes()
    }

    /// X25519 between the private half and `theirPublic`, 32 bytes.
    #[wasm_bindgen(js_name = dhBytes)]
    pub fn dh_bytes(&self, their_public: &[u8]) -> Result<Vec<u8>, JsValue> {
        if their_public.len() != 32 {
            return Err(invalid("a peer public key is 32 bytes"));
        }
        Ok(self.inner.dh_bytes(their_public.to_vec()))
    }
}

// ---- The server in memory ----

/// The whole server in memory, for the web client's tests: it is a
/// `TransportSeam` (its `send`), so a test opens a `Core` over it and
/// drives a group end to end with no network and no sign-in
/// (`signIn` with a token, then `Core.setSessionToken`).
#[wasm_bindgen(js_name = ModelServer)]
pub struct WasmModelServer {
    inner: Arc<ModelServer>,
}

#[wasm_bindgen(js_class = ModelServer)]
impl WasmModelServer {
    /// A server at the origin, empty, deterministic from the seed (its
    /// first 32 bytes; shorter is padded with zeros).
    #[wasm_bindgen(constructor)]
    pub fn new(base_url: String, seed: &[u8]) -> WasmModelServer {
        WasmModelServer { inner: ModelServer::open(base_url, seed.to_vec()) }
    }

    /// A session token that signs in as the user: what a test hands to
    /// `Core.setSessionToken` instead of a login.
    #[wasm_bindgen(js_name = signIn)]
    pub fn sign_in(&self, token: String, user_id: String) -> Result<(), JsValue> {
        self.inner.sign_in(token, id(&user_id, "userId")?);
        Ok(())
    }

    /// The server ends a session: the token signs in as nobody from now on.
    #[wasm_bindgen(js_name = signOut)]
    pub fn sign_out(&self, token: String) {
        self.inner.sign_out(token)
    }

    /// Whether a blob is in the bucket.
    #[wasm_bindgen(js_name = hasBlob)]
    pub fn has_blob(&self, key: String) -> bool {
        self.inner.has_blob(key)
    }

    /// The bucket's lifecycle rule, run once: every file uploaded 28 days
    /// ago or longer on the server's clock (`advance`) is gone.
    #[wasm_bindgen(js_name = expireFiles)]
    pub fn expire_files(&self) {
        self.inner.expire_files()
    }

    /// Moves the relay's clock forward.
    pub fn advance(&self, ms: f64) {
        self.inner.advance(ms as i64)
    }

    /// Runs the relay's hourly sweeps once: eviction and request expiry.
    pub fn sweep(&self) {
        self.inner.sweep()
    }

    /// The relay and the device service are down (their calls answer
    /// `unavailable`) or back: what stops a sync. The rest keeps
    /// answering; `setOutageOf` takes one part down, `setOffline` all.
    #[wasm_bindgen(js_name = setOutage)]
    pub fn set_outage(&self, outage: bool) {
        self.inner.set_outage(outage)
    }

    /// One part of the server is down or back: a service answers
    /// `unavailable`, the bucket and Kratos HTTP 503.
    #[wasm_bindgen(js_name = setOutageOf)]
    pub fn set_outage_of(&self, #[wasm_bindgen(unchecked_param_type = "ServerPart")] part: String, outage: bool) -> Result<(), JsValue> {
        let part = match part.as_str() {
            "group" => ServerPart::Group,
            "relay" => ServerPart::Relay,
            "device" => ServerPart::Device,
            "storage" => ServerPart::Storage,
            "bucket" => ServerPart::Bucket,
            "kratos" => ServerPart::Kratos,
            other => return Err(invalid(&format!("no such part of the server: {other:?}"))),
        };
        self.inner.set_outage_of(part, outage);
        Ok(())
    }

    /// The device has no network: no request gets an answer at all, the
    /// sign-in, the bucket and every service alike.
    #[wasm_bindgen(js_name = setOffline)]
    pub fn set_offline(&self, offline: bool) {
        self.inner.set_offline(offline)
    }

    /// The transport seam: one request, answered by the models.
    #[wasm_bindgen(unchecked_return_type = "TransportResponse")]
    pub async fn send(&self, #[wasm_bindgen(unchecked_param_type = "TransportRequest")] request: JsValue) -> Result<JsValue, JsValue> {
        let request = request_from_js(&request).map_err(|m| invalid(&format!("request: {m}")))?;
        let response = self.inner.send(request).await.map_err(|e| js_sys::Error::new(&e.to_string()))?;
        Ok(Obj::new().set("status", f64::from(response.status)).set("headers", headers_to_js(&response.headers)).set("body", Uint8Array::from(response.body.as_slice())).done())
    }
}

fn request_from_js(v: &JsValue) -> Result<Request, String> {
    let headers = Array::from(&prop(v, "headers")?).iter().map(|h| Ok(Header { name: string_prop(&h, "name")?, value: string_prop(&h, "value")? })).collect::<Result<Vec<_>, String>>()?;
    let body = prop(v, "body")?;
    let body = body.dyn_ref::<Uint8Array>().ok_or("body: not a Uint8Array")?.to_vec();
    Ok(Request { method: string_prop(v, "method")?, url: string_prop(v, "url")?, headers, body })
}
