import CryptoKit
import Foundation

/// SHA-1 for the UUIDv5 check only (the RFC names it; nothing secret hangs
/// on it).
enum Insecure {
    static func sha1(_ data: Data) -> [UInt8] {
        Array(CryptoKit.Insecure.SHA1.hash(data: data))
    }
}
