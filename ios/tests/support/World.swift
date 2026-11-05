import DeappjeCore
import DeappjeShell
import Foundation

// The feature suite's world (docs/01-deappje/03-testing.md, "Feature
// suites"): one in-memory server, the phones over it, and the steps every
// scenario shares. Nothing here is mocked in the core: a phone is a real
// `Core` over the model server, its seams in memory.

/// The relay's window and an hour (`02-relay.md`).
public let hourMs: Int64 = 60 * 60 * 1000
public let windowMs: Int64 = 672 * hourMs
public let dayMs: Int64 = 24 * hourMs

/// A clock a test moves. It ticks one millisecond per reading, so two
/// writes in a world never share a time.
public final class TickingClock: Clock, @unchecked Sendable {
    private let lock = NSLock()
    private var now: Int64

    public init(nowMs: Int64) {
        now = nowMs
    }

    public func nowMs() -> Int64 {
        lock.withLock {
            now += 1
            return now
        }
    }

    public func advance(ms: Int64) {
        lock.withLock { now += ms }
    }
}

/// A step of a scenario that did not go as the scenario needs.
public struct Unexpected: Error, CustomStringConvertible {
    public let description: String

    public init(_ description: String) {
        self.description = description
    }
}

/// One phone of the suite: a core over the model server with its seams in
/// view. Reopening over the same seams is the same device (F03).
public struct Phone: @unchecked Sendable {
    public let core: Core
    public let userId: Uuid
    public let storage: MemoryStorage
    public let secrets: MemorySecrets
    public let deviceKey: SoftwareDeviceKey
    public let clock: TickingClock
}

/// One model server and the phones over it, sharing one clock: every write
/// in a world is later than the one before.
public final class World: @unchecked Sendable {
    public static let origin = "https://app.example"

    public let server: ModelServer
    public let clock: TickingClock
    private let lock = NSLock()
    private var phones: UInt64 = 0
    private var people = 0

    public init(seed: UInt8, nowMs: Int64 = 1_700_000_000_000) {
        server = ModelServer.open(baseUrl: World.origin, seed: Data(repeating: seed, count: 32))
        clock = TickingClock(nowMs: nowMs)
    }

    private func nextPhone() -> UInt64 {
        lock.withLock {
            phones += 1
            return phones
        }
    }

    private func core(storage: MemoryStorage, secrets: MemorySecrets, deviceKey: SoftwareDeviceKey, seed: UInt64, via transport: Transport? = nil) -> Core {
        Core(transport: transport ?? server, storage: storage, secrets: secrets, deviceKey: deviceKey, random: SeededRandom(seed: seed), clock: clock, baseUrl: World.origin)
    }

    /// A phone signed in as `userId`: the server knows a token, the core is
    /// given it (`setSessionToken`), `restoreSession` yields the identity and
    /// the device registers as `ios`. Over `kept` it is a phone reopened: the
    /// same storage, secrets and key, the session read back from the secrets.
    public func phone(_ userId: Uuid, kept: Phone? = nil, via transport: Transport? = nil) async throws -> Phone {
        let n = nextPhone()
        let storage = kept?.storage ?? MemoryStorage()
        let secrets = kept?.secrets ?? MemorySecrets()
        let deviceKey = kept?.deviceKey ?? SoftwareDeviceKey()
        let core = core(storage: storage, secrets: secrets, deviceKey: deviceKey, seed: 1000 + n, via: transport)
        if kept == nil {
            let token = "tok-\(n)"
            server.signIn(token: token, userId: userId)
            await core.setSessionToken(token: token)
        }
        let identity = try await core.restoreSession()
        guard identity?.id == userId else { throw Unexpected("the kept token signs in as \(String(describing: identity)), not \(userId)") }
        try await core.registerDevice(platform: "ios")
        return Phone(core: core, userId: userId, storage: storage, secrets: secrets, deviceKey: deviceKey, clock: clock)
    }

    /// A phone started again over what it kept, as it is before anything
    /// reaches the server: the same storage, secrets and key, nobody
    /// restored yet. What the core answers from its own store, it answers
    /// here.
    public func restarted(_ kept: Phone, via transport: Transport? = nil) -> Phone {
        let n = nextPhone()
        return Phone(core: core(storage: kept.storage, secrets: kept.secrets, deviceKey: kept.deviceKey, seed: 1000 + n, via: transport), userId: kept.userId, storage: kept.storage, secrets: kept.secrets, deviceKey: kept.deviceKey, clock: clock)
    }

    /// A phone signed in as nobody: no token.
    public func anonymous() -> Phone {
        let n = nextPhone()
        let (storage, secrets, deviceKey) = (MemoryStorage(), MemorySecrets(), SoftwareDeviceKey())
        return Phone(core: core(storage: storage, secrets: secrets, deviceKey: deviceKey, seed: 1000 + n), userId: "", storage: storage, secrets: secrets, deviceKey: deviceKey, clock: clock)
    }

    /// Three users nobody else in the world is: A (whose second device signs
    /// in as A too), B and C.
    public func users() -> (a: Uuid, b: Uuid, c: Uuid) {
        lock.withLock {
            func next() -> Uuid {
                people += 1
                return String(format: "10000000-0000-4000-8000-%012x", people)
            }
            return (next(), next(), next())
        }
    }

    /// Moves the relay's clock past the window and runs its sweeps.
    public func windowPasses() {
        server.advance(ms: windowMs + hourMs)
        server.sweep()
    }
}

/// The phone's own network, between a core and the server: up, or down
/// the way a phone without a connection is, where the request never
/// leaves (the transport throws, which is not the server's outage).
public final class PhoneNetwork: Transport, @unchecked Sendable {
    private let server: Transport
    private let lock = NSLock()
    private var isDown = false

    public init(to server: Transport) {
        self.server = server
    }

    /// Whether the phone has no connection.
    public var down: Bool {
        get { lock.withLock { isDown } }
        set { lock.withLock { isDown = newValue } }
    }

    public func send(request: Request) async throws -> Response {
        if down {
            throw TransportError.Network("The Internet connection appears to be offline.")
        }
        return try await server.send(request: request)
    }
}

/// A group profile with the name.
public func profile(_ name: String, _ description: String = "") -> ObjectBody {
    .groupProfile(GroupProfile(name: name, description: description, avatar: Data(), messageRetentionMonths: nil, kind: .group))
}

/// A group with its profile, synced: the creator holds it.
public func newGroup(_ a: Phone, _ name: String) async throws -> Uuid {
    let g = try await a.core.createGroup(parentGroupId: nil)
    _ = try await a.core.createObject(groupId: g, parentId: nil, body: profile(name))
    let report = try await a.core.sync()
    guard report.failed.isEmpty else { throw Unexpected("the new group's sync failed: \(report.failed)") }
    return g
}

/// A post by `a`, in the outbox until its next sync.
public func post(_ a: Phone, _ g: Uuid, _ text: String) async throws -> Uuid {
    try await a.core.createObject(groupId: g, parentId: nil, body: .post(Post(text: text)))
}

/// An invite link as shared: the origin and all.
public func invite(_ a: Phone, _ g: Uuid, role: String = "member") async throws -> String {
    let link = try await a.core.createInvite(groupId: g, role: role, expiresAtMs: 0, maxUses: 0)
    _ = try await a.core.sync()
    return World.origin + link
}

/// Holder `a` approves the request of `device`, found by its device id.
public func approve(_ a: Phone, _ device: Phone) async throws {
    let id = await device.core.deviceId()
    let pending = try await a.core.pendingKeyRequests()
    guard let request = pending.first(where: { $0.deviceId == id }) else { throw Unexpected("no request from \(id) in \(pending)") }
    try await a.core.approveKeyRequest(requestId: request.requestId)
}

/// `b` joins `a`'s group through an invite and is approved; afterwards `b`
/// holds the key.
public func addMember(_ a: Phone, _ b: Phone, _ g: Uuid, role: String = "member") async throws {
    let link = try await invite(a, g, role: role)
    let joined = try await b.core.join(link: link)
    guard joined.groupId == g else { throw Unexpected("joined \(joined.groupId), not \(g)") }
    try await approve(a, b)
    let report = try await b.core.sync()
    guard report.keysReceived.contains(g) else { throw Unexpected("no key of \(g) after the approval: \(report)") }
}

/// `a2`, another device of `a`'s user, asks on its sync and `a` approves it.
public func addOwnDevice(_ a: Phone, _ a2: Phone, _ g: Uuid) async throws {
    let asked = try await a2.core.sync()
    guard asked.failed.isEmpty else { throw Unexpected("asking for keys failed: \(asked.failed)") }
    try await approve(a, a2)
    let report = try await a2.core.sync()
    guard report.keysReceived.contains(g) else { throw Unexpected("no key of \(g) after the approval: \(report)") }
}

/// Every phone syncs, in the order given; none may fail.
public func syncAll(_ phones: Phone...) async throws {
    for phone in phones {
        let report = try await phone.core.sync()
        guard report.failed.isEmpty else { throw Unexpected("a sync failed: \(report.failed)") }
    }
}

/// The group as the phone's `listGroups` has it.
public func group(_ a: Phone, _ g: Uuid) async throws -> GroupView? {
    try await a.core.listGroups().first { $0.id == g }
}

/// The error an operation fails with; nil when it went through or failed
/// with something that is not the core's.
public func failure<T>(_ operation: () async throws -> T) async -> CoreError? {
    do {
        _ = try await operation()
        return nil
    } catch let error as CoreError {
        return error
    } catch {
        return nil
    }
}

extension CoreError {
    /// The error's kind, as `03-testing.md` names them (`forbidden`,
    /// `not_signed_in`, `invalid`, `api`).
    public var kind: String {
        switch self {
        case .Api: "api"
        case .NotSignedIn: "not_signed_in"
        case .NoKey: "no_key"
        case .Invalid: "invalid"
        case .Unknown: "unknown"
        case .Forbidden: "forbidden"
        case .Login: "login"
        case .Link: "link"
        case .Crypto: "crypto"
        case .Pin: "pin"
        }
    }

    /// The Connect code of an `api` error.
    public var code: String? {
        if case let .Api(code, _) = self { return code }
        return nil
    }
}

/// RFC 4122 version 5, written out here so a test checks the core's
/// derived ids against the document's rule and not against the core.
public func uuidV5(namespace: Uuid, name: Data) -> Uuid {
    var message = uuidBytes(namespace)
    message.append(name)
    var digest = Array(Insecure.sha1(message).prefix(16))
    digest[6] = (digest[6] & 0x0F) | 0x50
    digest[8] = (digest[8] & 0x3F) | 0x80
    let hex = digest.map { String(format: "%02x", $0) }.joined()
    let parts = [hex.prefix(8), hex.dropFirst(8).prefix(4), hex.dropFirst(12).prefix(4), hex.dropFirst(16).prefix(4), hex.dropFirst(20)]
    return parts.map(String.init).joined(separator: "-")
}

/// The 16 bytes of an id.
public func uuidBytes(_ id: Uuid) -> Data {
    let hex = Array(id.replacingOccurrences(of: "-", with: ""))
    var out = Data(capacity: 16)
    var i = 0
    while i + 1 < hex.count {
        out.append(UInt8(String(hex[i...i + 1]), radix: 16) ?? 0)
        i += 2
    }
    return out
}
