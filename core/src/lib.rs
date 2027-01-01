//! deappje's client core: what every device runs identically, whatever its
//! shell (`docs/01-deappje/01-architecture.md`, "The shells"). The core
//! owns the keyring and every cryptographic operation, the object envelope,
//! ids, the sync engine, the local store, the conflict rebase, the note
//! CRDT and the type schemas; a shell renders its state and does what only
//! the platform can, through the seams in [`shell`].
//!
//! Nothing here reads a clock, draws randomness or holds a device's private
//! key: those come from the shell, which is what makes the core
//! deterministic under test and buildable for the browser and both phones
//! from one source.
//!
//! Layers, bottom up: [`wire`] (protobuf wire format), [`crypto`] (HPKE,
//! AEAD, hashes), [`ids`], [`envelope`], [`keyring`], [`trust`], [`invite`],
//! [`schema`] (typed fields, documents), [`types`] (the object types),
//! [`rebase`] (the conflict rebase), [`api`] (the answer codes), [`relay`]
//! (the relay's contract), [`keys`] (the key exchange over `device`'s),
//! [`store`] (the local store and the outbox), [`sync`] (the engine),
//! [`notes`] (the note CRDT), [`proto`] (the API's messages), [`transport`]
//! (HTTP as the shell does it), [`connect`] (the server over Connect),
//! [`kratos`] (signing in), [`harness`] (the in-memory models the tests
//! drive). Beside them the derivations, pure functions over what the
//! device holds that every shell shows and none computes: [`civil`]
//! (dates), [`timeline`], [`calendar`], [`money`] (shares, balances,
//! settle up), [`polls`] (tallies), [`unread`] (counts against this
//! device's markers), [`export`] (the bundle a person reads without the
//! app, a [`zip`] written by hand), [`pairing`] (what a device's QR says),
//! [`approval`] (why a tap approved nothing), [`location`] (when a fix is
//! written, which positions show).

#![forbid(unsafe_code)]
#![warn(missing_docs)]

pub mod api;
pub mod approval;
pub mod calendar;
pub mod civil;
pub mod connect;
pub mod crypto;
pub mod envelope;
pub mod export;
pub mod facade;
pub mod harness;
pub mod ids;
pub mod invite;
pub mod keyring;
pub mod keys;
pub mod kratos;
pub mod location;
pub mod money;
pub mod notes;
pub mod pairing;
pub mod polls;
pub mod proto;
pub mod rebase;
pub mod relay;
pub mod rng;
pub mod schema;
pub mod shell;
pub mod store;
pub mod sync;
pub mod timeline;
pub mod transport;
pub mod trust;
pub mod types;
pub mod unread;
pub mod wasm;
pub mod wire;
pub mod zip;

#[cfg(not(target_arch = "wasm32"))]
uniffi::setup_scaffolding!();

// An id crosses the bindings as its text.
#[cfg(not(target_arch = "wasm32"))]
uniffi::custom_type!(Uuid, String, {
    remote,
    lower: |id| id.to_string(),
    try_lift: |s| Ok(Uuid::parse_str(&s)?),
});

#[cfg(not(target_arch = "wasm32"))]
use uuid::Uuid;

/// The core's version, for a shell to show.
#[cfg_attr(not(target_arch = "wasm32"), uniffi::export)]
pub fn core_version() -> String {
    env!("CARGO_PKG_VERSION").to_owned()
}
