//! Pairing by scan (`docs/01-deappje/02-device.md`, "By QR scan"): the
//! device that asks for keys shows a QR, a holder in the same room scans
//! it and approves. What the QR says is the asking device's id and the
//! SHA-256 of its public key:
//!
//! ```text
//! deappje://pair/<device id>/<64 hexadecimal digits>
//! ```
//!
//! The fingerprint a person reads off the screen is the first sixty bits
//! of that same hash; the scan carries all of it, so a server that offers
//! another key under the device's id is caught on the whole hash, not on
//! twelve symbols. The holder's core finds the open requests of that
//! device and approves them only when the key each one carries hashes to
//! what was scanned. The text carries no secret: it is what the server
//! knows already, which is why a screenshot of it gives nobody a key.

use std::fmt;

use uuid::Uuid;

use crate::crypto::hash::sha256;
use crate::trust::fingerprint_of_digest;

/// What a pairing code starts with.
pub const PREFIX: &str = "deappje://pair/";

/// What a pairing QR says.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PairingCode {
    /// The device asking for keys.
    pub device_id: Uuid,
    /// SHA-256 of its public key.
    pub key_hash: [u8; 32],
}

impl PairingCode {
    /// The code of a device with its public key.
    pub fn of(device_id: Uuid, public_key: &[u8; 32]) -> PairingCode {
        PairingCode { device_id, key_hash: sha256(public_key) }
    }

    /// The text the QR carries.
    pub fn text(&self) -> String {
        let hash: String = self.key_hash.iter().map(|b| format!("{b:02x}")).collect();
        format!("{PREFIX}{}/{hash}", self.device_id)
    }

    /// From scanned text, when it is a pairing code; space around it and
    /// the case of the digits do not matter.
    pub fn parse(text: &str) -> Option<PairingCode> {
        let (device, hash) = text.trim().strip_prefix(PREFIX)?.split_once('/')?;
        if hash.len() != 64 || !hash.is_ascii() {
            return None;
        }
        let mut key_hash = [0u8; 32];
        for (i, byte) in key_hash.iter_mut().enumerate() {
            *byte = u8::from_str_radix(&hash[2 * i..2 * i + 2], 16).ok()?;
        }
        Some(PairingCode { device_id: device.parse().ok()?, key_hash })
    }

    /// The fingerprint the device shows beside its QR.
    pub fn fingerprint(&self) -> String {
        fingerprint_of_digest(&self.key_hash)
    }

    /// Whether a public key is the one the code was made from.
    pub fn matches(&self, public_key: &[u8]) -> bool {
        sha256(public_key) == self.key_hash
    }
}

/// Why a scan approved nothing.
#[derive(Debug, Clone, PartialEq, Eq)]
#[cfg_attr(not(target_arch = "wasm32"), derive(uniffi::Error))]
pub enum PairingError {
    /// The text scanned is not a pairing code.
    NotACode,
    /// The device has no open request this device may approve: it has not
    /// asked yet (it asks at its first sync), it holds the keys already,
    /// or this device holds no key of the groups it asked for.
    NoRequest {
        /// The device scanned.
        device_id: Uuid,
    },
    /// The server offers another public key for the device than the one
    /// its screen showed. Nothing was approved; the person is told.
    Mismatch {
        /// The device scanned.
        device_id: Uuid,
        /// The fingerprint of the key the QR was made from.
        shown: String,
        /// The fingerprint of the key the request carries.
        offered: String,
    },
    /// The code was right and approving failed: the server could not be
    /// reached, or a key pinned for the device is not the one offered.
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

impl fmt::Display for PairingError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            PairingError::NotACode => f.write_str("not a pairing code"),
            PairingError::NoRequest { device_id } => write!(f, "device {device_id} has no request to approve"),
            PairingError::Mismatch { device_id, shown, offered } => write!(f, "device {device_id} showed key {shown} but the server offers {offered}"),
            PairingError::Failed { detail, .. } => f.write_str(detail),
        }
    }
}

impl std::error::Error for PairingError {}

impl From<crate::facade::CoreError> for PairingError {
    fn from(e: crate::facade::CoreError) -> Self {
        let code = match &e {
            crate::facade::CoreError::Api { code, .. } => Some(code.clone()),
            _ => None,
        };
        PairingError::Failed { kind: e.kind().to_owned(), code, detail: e.to_string() }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::trust::fingerprint;

    #[test]
    fn a_code_is_the_device_and_the_whole_hash_of_its_key() {
        let (device, key) = (Uuid::from_u128(0xD1), [7u8; 32]);
        let code = PairingCode::of(device, &key);
        let text = code.text();
        assert_eq!(text, format!("deappje://pair/00000000-0000-0000-0000-0000000000d1/{}", sha256(&key).iter().map(|b| format!("{b:02x}")).collect::<String>()));
        assert_eq!(PairingCode::parse(&text), Some(code.clone()));
        assert_eq!(PairingCode::parse(&format!("  {}\n", text.to_uppercase().replace("DEAPPJE://PAIR/", PREFIX))), Some(code.clone()), "space and case");
        assert_eq!(code.fingerprint(), fingerprint(&key), "what the person reads is the start of what the scan carries");
        assert!(code.matches(&key) && !code.matches(&[8u8; 32]) && !code.matches(&[7u8; 31]));
    }

    #[test]
    fn what_is_not_a_code_is_refused() {
        let good = PairingCode::of(Uuid::from_u128(1), &[1; 32]).text();
        for bad in ["", "hello", "https://app.example/join/abc#def", &good[..good.len() - 1], &format!("{good}0"), &good.replace("pair", "join"), "deappje://pair/not-an-id/00", &format!("{}zz", &good[..good.len() - 2]), &format!("{}é", &good[..good.len() - 2])] {
            assert_eq!(PairingCode::parse(bad), None, "{bad}");
        }
    }
}
