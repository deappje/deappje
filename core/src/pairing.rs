//! Pairing by scan (`docs/01-deappje/02-device.md`, "By QR scan"): the
//! device that asks for keys shows a QR, a holder in the same room scans
//! it and approves. What the QR says is the asking device's id, the
//! SHA-256 of its public key, and a secret of that device's own:
//!
//! ```text
//! deappje://pair/<device id>/<64 hexadecimal digits>/<64 hexadecimal digits>
//! ```
//!
//! The fingerprint a person reads off the screen is the first sixty bits
//! of the hash; the scan carries all of it, so a server that offers
//! another key under the device's id is caught on the whole hash, not on
//! twelve symbols. The holder's core finds the open requests of that
//! device and approves them only when the key each one carries hashes to
//! what was scanned.
//!
//! The secret (32 bytes, since 2027-01-01) is what the two devices share
//! that the server never sees: the holder seals every wrap it makes for
//! the scan under it (`crate::keyring`, `Binding::Pairing`), and the
//! asking device opens a wrap bound to its pairing only under it. So the
//! scan proves the asking device's key to the holder, and the wrap proves
//! to the asking device that whoever made it saw its screen: a server
//! that answers the request itself hands over nothing the device takes.
//! A code is therefore to be shown, not sent: whoever has read it, and
//! the server with them, could hand this device a first key of their own
//! making for a group it asks for. It gives nobody a key of any group. A
//! device keeps one secret for as long as it is registered (a shell reads
//! its code once and shows it; a secret spent by its first scan would
//! leave a code on the screen that pairs nothing) and mints another when
//! it is taken off the account.
//!
//! A code without a secret, as every code was before, is no code: a wrap
//! could not be bound to anything its device holds.

use std::fmt;

use uuid::Uuid;

use crate::crypto::hash::sha256;
use crate::trust::fingerprint_of_digest;

/// What a pairing code starts with.
pub const PREFIX: &str = "deappje://pair/";

/// What a pairing QR says.
#[derive(Clone, PartialEq, Eq)]
pub struct PairingCode {
    /// The device asking for keys.
    pub device_id: Uuid,
    /// SHA-256 of its public key.
    pub key_hash: [u8; 32],
    /// Its pairing secret: what a wrap made for this scan is bound to.
    pub secret: [u8; 32],
}

impl fmt::Debug for PairingCode {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "PairingCode({}, {}, ..)", self.device_id, self.fingerprint())
    }
}

/// Thirty-two bytes as 64 hexadecimal digits.
pub(crate) fn hex(bytes: &[u8; 32]) -> String {
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}

/// Thirty-two bytes from 64 hexadecimal digits of either case.
pub(crate) fn unhex(text: &str) -> Option<[u8; 32]> {
    if text.len() != 64 || !text.is_ascii() {
        return None;
    }
    let mut out = [0u8; 32];
    for (i, byte) in out.iter_mut().enumerate() {
        *byte = u8::from_str_radix(&text[2 * i..2 * i + 2], 16).ok()?;
    }
    Some(out)
}

impl PairingCode {
    /// The code of a device with its public key and its pairing secret.
    pub fn of(device_id: Uuid, public_key: &[u8; 32], secret: [u8; 32]) -> PairingCode {
        PairingCode { device_id, key_hash: sha256(public_key), secret }
    }

    /// The text the QR carries.
    pub fn text(&self) -> String {
        format!("{PREFIX}{}/{}/{}", self.device_id, hex(&self.key_hash), hex(&self.secret))
    }

    /// From scanned text, when it is a pairing code; space around it and
    /// the case of the digits do not matter.
    pub fn parse(text: &str) -> Option<PairingCode> {
        let (device, rest) = text.trim().strip_prefix(PREFIX)?.split_once('/')?;
        let (hash, secret) = rest.split_once('/')?;
        Some(PairingCode { device_id: device.parse().ok()?, key_hash: unhex(hash)?, secret: unhex(secret)? })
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
    fn a_code_is_the_device_the_whole_hash_of_its_key_and_its_secret() {
        let (device, key, secret) = (Uuid::from_u128(0xD1), [7u8; 32], [0xAB; 32]);
        let code = PairingCode::of(device, &key, secret);
        let text = code.text();
        assert_eq!(text, format!("deappje://pair/00000000-0000-0000-0000-0000000000d1/{}/{}", sha256(&key).iter().map(|b| format!("{b:02x}")).collect::<String>(), "ab".repeat(32)));
        assert_eq!(PairingCode::parse(&text), Some(code.clone()));
        assert_eq!(PairingCode::parse(&text).unwrap().secret, secret);
        assert!(!format!("{code:?}").contains("abab"), "the secret is not in what a log would print");
        assert_eq!(PairingCode::parse(&format!("  {}\n", text.to_uppercase().replace("DEAPPJE://PAIR/", PREFIX))), Some(code.clone()), "space and case");
        assert_eq!(code.fingerprint(), fingerprint(&key), "what the person reads is the start of what the scan carries");
        assert!(code.matches(&key) && !code.matches(&[8u8; 32]) && !code.matches(&[7u8; 31]));
    }

    #[test]
    fn what_is_not_a_code_is_refused() {
        let good = PairingCode::of(Uuid::from_u128(1), &[1; 32], [2; 32]).text();
        // A code as it was before it carried a secret: nothing a wrap could
        // be bound to.
        let before = &good[..good.len() - 65];
        for bad in ["", "hello", "https://app.example/join/abc#def", before, &good[..good.len() - 1], &format!("{good}0"), &good.replace("pair", "join"), "deappje://pair/not-an-id/00/00", &format!("{}zz", &good[..good.len() - 2]), &format!("{}é", &good[..good.len() - 2]), &format!("{good}/00")] {
            assert_eq!(PairingCode::parse(bad), None, "{bad}");
        }
    }
}
