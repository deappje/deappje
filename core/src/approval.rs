//! Approving a key request by hand (`docs/01-deappje/02-device.md`): a
//! holder's screen lists the requests it may answer, a person picks one,
//! and the core wraps the group's keys for the device that asked. Two
//! things stand between the tap and the wrap, and each has its refusal
//! here.
//!
//! **What the person saw is what is approved.** The list is the server's
//! answer, and so is the request as it stands when the tap comes. The
//! shell hands back what it showed (the device, its fingerprint, whether
//! the invite vouched for it) and the core wraps only when the request
//! still says the same: a server that puts another device or another key
//! under the request's id between the list and the tap gets
//! [`ApprovalError::Changed`] and no key.
//!
//! **A wrap needs a secret the two devices share.** The keys go out bound
//! (`crate::keyring`): to the secret of the invite the request came
//! through, when this device holds it and the request's tag is its, or
//! to the parent's key for a subgroup. A request with neither has
//! nothing a tap can bind its keys to; that device is approved by
//! scanning or pasting its pairing code
//! ([`crate::facade::Core::approve_pairing`]), which carries its secret.
//! Comparing two fingerprints by eye proves the asking device to the
//! holder and nothing to the asking device, which would have to take its
//! first key from whoever the server says approved it.

use std::fmt;

use uuid::Uuid;

/// Why a tap approved nothing.
#[derive(Debug, Clone, PartialEq, Eq)]
#[cfg_attr(not(target_arch = "wasm32"), derive(uniffi::Error))]
pub enum ApprovalError {
    /// The request is no longer open: another holder answered it, its
    /// device was removed, or its user is no longer a member.
    Gone,
    /// The server now offers, under the same request, another device,
    /// another key or another invite than the screen showed. Nothing was
    /// wrapped; the list is to be read again, and a key that keeps
    /// changing is not to be approved at all.
    Changed {
        /// The device the screen showed.
        device_id: Uuid,
        /// The fingerprint the screen showed.
        shown: String,
        /// The fingerprint of the key the request carries now.
        offered: String,
    },
    /// Nothing this device shares with the asking one: no invite this
    /// device holds vouches for the request, and the group is no subgroup
    /// of one whose key both would hold. Scan or paste that device's
    /// pairing code instead, or send it an invite link.
    NeedsPairing {
        /// The device asking.
        device_id: Uuid,
    },
    /// The request was what the screen showed and approving failed: the
    /// server could not be reached or refused, or a key pinned for the
    /// device is not the one offered.
    Failed {
        /// The [`crate::facade::CoreError`] variant, as the browser names
        /// it (`api`, `not_signed_in`, `no_key`, `crypto`, `pin`).
        kind: String,
        /// The server's code, for an `api` failure.
        code: Option<String>,
        /// What went wrong.
        detail: String,
    },
}

impl fmt::Display for ApprovalError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            ApprovalError::Gone => f.write_str("the request is gone"),
            ApprovalError::Changed { device_id, shown, offered } => write!(f, "the request showed device {device_id} with key {shown}; the server now offers {offered}"),
            ApprovalError::NeedsPairing { device_id } => write!(f, "device {device_id} shares no secret with this one: scan or paste its pairing code"),
            ApprovalError::Failed { detail, .. } => f.write_str(detail),
        }
    }
}

impl std::error::Error for ApprovalError {}

impl From<crate::facade::CoreError> for ApprovalError {
    fn from(e: crate::facade::CoreError) -> Self {
        let code = match &e {
            crate::facade::CoreError::Api { code, .. } => Some(code.clone()),
            _ => None,
        };
        ApprovalError::Failed { kind: e.kind().to_owned(), code, detail: e.to_string() }
    }
}
