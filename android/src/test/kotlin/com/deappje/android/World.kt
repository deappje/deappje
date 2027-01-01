package com.deappje.android

import com.deappje.android.shell.SoftwareDeviceKey
import java.lang.reflect.Modifier
import java.security.MessageDigest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import uniffi.deappje_core.Clock
import uniffi.deappje_core.Core
import uniffi.deappje_core.CoreException
import uniffi.deappje_core.GroupKind
import uniffi.deappje_core.GroupProfile
import uniffi.deappje_core.ModelServer
import uniffi.deappje_core.ObjectBody
import uniffi.deappje_core.ObjectView
import uniffi.deappje_core.PendingRequestView
import uniffi.deappje_core.Post
import uniffi.deappje_core.SyncFailure
import uniffi.deappje_core.Uuid

// The feature suite's world (docs/01-deappje/03-testing.md, "Feature
// suites"): one in-memory ModelServer and the phones over it, every seam in
// memory and nothing mocked in the core. The web client's suite has the
// same world in frontend/react/src/core/testing.ts.

const val ORIGIN = "https://app.example"

/** The relay's window (docs/01-deappje/02-relay.md). */
const val HOUR_MS = 60L * 60 * 1000
const val WINDOW_MS = 672 * HOUR_MS

/** A clock a test moves. It ticks one millisecond a reading, so two writes never share a time. */
class TickingClock(private var now: Long) : Clock {
    @Synchronized override fun nowMs(): Long = ++now

    @Synchronized fun advance(ms: Long) {
        now += ms
    }
}

/** What a phone keeps: a core reopened over it is the same device (F03). */
class Kept(val storage: MemoryStorage = MemoryStorage(), val secrets: MemorySecrets = MemorySecrets(), val random: SeededRandom)

/** One phone of the suite: a core over the model server, its seams in view. */
class Phone(val core: Core, val userId: Uuid, val kept: Kept) {
    val storage: MemoryStorage get() = kept.storage
    val secrets: MemorySecrets get() = kept.secrets
}

/** Three users nobody else in the world is. */
data class Users(val a: Uuid, val b: Uuid, val c: Uuid)

/** One model server and the phones over it, sharing one clock: every write in a world is later than the one before. */
class World(seed: Int = 1) {
    val server: ModelServer = ModelServer.open(ORIGIN, ByteArray(32) { seed.toByte() })
    val clock = TickingClock(1_700_000_000_000)
    private var phoneCount = 0
    private var userCount = 0

    /**
     * A phone signed in as [userId]: the server knows a token, the core is
     * given it (`setSessionToken`), `restoreSession` yields the identity and
     * the device registers. Over [kept] it is a phone whose app was opened
     * again: the same storage, secrets and key, the session read back from
     * the secrets. A part of the server down, or no network at all, is the
     * model server's to play (`setOutageOf`, `setOffline`).
     */
    suspend fun phone(userId: Uuid, kept: Kept? = null): Phone {
        val n = ++phoneCount
        val seams = kept ?: Kept(random = SeededRandom(1_000L + n))
        val core = open(seams)
        if (kept == null) {
            val token = "tok-$n"
            server.signIn(token, userId)
            core.setSessionToken(token)
        }
        val identity = core.restoreSession()
        assertEquals(userId, identity?.id)
        core.registerDevice(PLATFORM)
        return Phone(core, userId, seams)
    }

    /**
     * The same phone with its app opened again and nobody asked: the same
     * storage, secrets and key, and not one call to the server, so it can
     * be opened while the server, or a part of it, is out of reach.
     */
    fun reopened(phone: Phone): Phone = Phone(open(phone.kept), phone.userId, phone.kept)

    /**
     * A phone as it is right after its first sign-in: the server knows its
     * token and has heard nothing else of it. Asking who it is and
     * registering the device are the app's to do.
     */
    suspend fun fresh(userId: Uuid): Phone {
        val n = ++phoneCount
        val seams = Kept(random = SeededRandom(1_000L + n))
        val core = open(seams)
        server.signIn("tok-$n", userId)
        core.setSessionToken("tok-$n")
        return Phone(core, userId, seams)
    }

    /** A phone signed in as nobody: no token. */
    fun anonymous(): Phone {
        val seams = Kept(random = SeededRandom(1_000L + ++phoneCount))
        return Phone(open(seams), "", seams)
    }

    private fun open(kept: Kept): Core =
        Core(server, kept.storage, kept.secrets, SoftwareDeviceKey.keptOrMinted(kept.secrets, kept.random), kept.random, clock, ORIGIN)

    /** A is the first user, B and C are others; A's second device signs in as A. */
    fun users(): Users {
        fun next() = "10000000-0000-4000-8000-%012x".format(++userCount)
        return Users(next(), next(), next())
    }

    /** Moves the relay's clock past the window and runs its sweeps. */
    fun windowPasses() {
        server.advance(WINDOW_MS + HOUR_MS)
        server.sweep()
    }

    companion object {
        /** What `registerDevice` is told by this shell. */
        const val PLATFORM = "android"
    }
}

fun profile(name: String, description: String = ""): ObjectBody =
    ObjectBody.GroupProfile(GroupProfile(name, description, ByteArray(0), null, GroupKind.GROUP))

/** A group with its profile, synced: the creator holds it. */
suspend fun newGroup(a: Phone, name: String): Uuid {
    val g = a.core.createGroup(null)
    a.core.createObject(g, null, profile(name))
    val report = a.core.sync()
    assertEquals(emptyList<SyncFailure>(), report.failures)
    return g
}

/** A post by [a], in the outbox until its next sync. */
suspend fun post(a: Phone, g: Uuid, text: String): Uuid = a.core.createObject(g, null, ObjectBody.Post(Post(text)))

/** An invite link as shared: the origin and all. */
suspend fun invite(a: Phone, g: Uuid, role: String = "member"): String {
    val link = a.core.createInvite(g, role, 0L, 0)
    a.core.sync()
    return ORIGIN + link
}

/** A tap on a request as the holder's screen showed it. */
suspend fun tap(a: Phone, request: PendingRequestView) = a.core.approveKeyRequest(request.requestId, request.deviceId, request.fingerprint, request.inviteVerified)

/**
 * Holder [a] approves the request of [device], found by its device id: by a tap when the invite it came through
 * vouches for it (or a parent's key is shared), and by its pairing code when nothing is (`needsPairing`).
 */
suspend fun approve(a: Phone, device: Phone) {
    val id = device.core.deviceId()
    val request = a.core.pendingKeyRequests().firstOrNull { it.deviceId == id }
    assertNotNull("a request from $id", request)
    if (request!!.needsPairing) a.core.approvePairing(device.core.pairingCode()) else tap(a, request)
}

/** [b] joins [a]'s group through an invite and is approved; afterwards [b] holds the key. */
suspend fun addMember(a: Phone, b: Phone, g: Uuid, role: String = "member") {
    val joined = b.core.join(invite(a, g, role))
    assertEquals(g, joined.groupId)
    approve(a, b)
    val report = b.core.sync()
    assertTrue(report.toString(), report.keysReceived.contains(g))
}

/** [a2], another device of [a]'s user, asks on its sync and [a] approves it. */
suspend fun addOwnDevice(a: Phone, a2: Phone, g: Uuid) {
    val asked = a2.core.sync()
    assertEquals(emptyList<SyncFailure>(), asked.failures)
    approve(a, a2)
    val report = a2.core.sync()
    assertTrue(report.toString(), report.keysReceived.contains(g))
}

suspend fun syncAll(vararg phones: Phone) {
    for (p in phones) {
        val report = p.core.sync()
        assertEquals(emptyList<SyncFailure>(), report.failures)
    }
}

/** The objects of one type, in id order as `listObjects` gives them. */
suspend inline fun <reified T : ObjectBody> ofType(p: Phone, g: Uuid): List<ObjectView> = p.core.listObjects(g).filter { it.body is T }

/** The body of an object, as its type. */
inline fun <reified T : ObjectBody> body(o: ObjectView?): T {
    assertNotNull(o)
    return o!!.body as T
}

/** The error a call into the core fails with. */
suspend fun failure(call: suspend () -> Unit): CoreException {
    try {
        call()
    } catch (e: CoreException) {
        return e
    }
    throw AssertionError("the call went through")
}

/**
 * A value as text, bytes included. The bindings' records are data classes
 * whose byte fields compare by identity, so two reads of one object are
 * never `equals`; their text is.
 */
fun canon(x: Any?): String = when (x) {
    null -> "null"
    is ByteArray -> x.joinToString("", "0x") { "%02x".format(it) }
    is String -> "\"$x\""
    is Number, is Boolean, is Enum<*> -> x.toString()
    is List<*> -> x.joinToString(",", "[", "]") { canon(it) }
    else -> x.javaClass.declaredFields
        .filter { !Modifier.isStatic(it.modifiers) }
        .joinToString(",", x.javaClass.simpleName + "(", ")") { f ->
            f.isAccessible = true
            f.name + "=" + canon(f.get(x))
        }
}

/** Two values the same, bytes included. */
fun assertSame(expected: Any?, actual: Any?) = assertEquals(canon(expected), canon(actual))

fun uuidBytes(id: Uuid): ByteArray = id.replace("-", "").chunked(2).map { it.toInt(16).toByte() }.toByteArray()

/** RFC 4122 version 5: SHA-1 over the namespace's bytes and the name, with the version and variant bits set. */
fun uuidV5(namespace: Uuid, name: ByteArray): Uuid {
    val h = MessageDigest.getInstance("SHA-1").run {
        update(uuidBytes(namespace))
        digest(name)
    }.copyOf(16)
    h[6] = ((h[6].toInt() and 0x0f) or 0x50).toByte()
    h[8] = ((h[8].toInt() and 0x3f) or 0x80).toByte()
    val x = h.joinToString("") { "%02x".format(it) }
    return "${x.substring(0, 8)}-${x.substring(8, 12)}-${x.substring(12, 16)}-${x.substring(16, 20)}-${x.substring(20)}"
}

/** The app's model over a phone's core, started as the app starts it: the kept session restored, the lists read. */
suspend fun app(phone: Phone): com.deappje.android.model.AppModel =
    com.deappje.android.model.AppModel(phone.core, ORIGIN, "test", "software X25519", zone = java.time.ZoneOffset.UTC).also { it.start() }
