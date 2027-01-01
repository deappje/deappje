package com.deappje.android.model

import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import uniffi.deappje_core.ApprovalException
import uniffi.deappje_core.Core
import uniffi.deappje_core.CoreException
import uniffi.deappje_core.GroupKind
import uniffi.deappje_core.GroupProfile
import uniffi.deappje_core.GroupView
import uniffi.deappje_core.LoginStart
import uniffi.deappje_core.ObjectBody
import uniffi.deappje_core.PendingRequestView
import uniffi.deappje_core.SyncFailure
import uniffi.deappje_core.SyncFailureKind
import uniffi.deappje_core.SyncReport
import uniffi.deappje_core.Uuid

/** Where the app is (docs/01-deappje/07-shells.md, "Screen map"). */
sealed interface Screen {
    data object Groups : Screen

    data object Approvals : Screen

    data object ThisDevice : Screen

    data class Group(val id: Uuid) : Screen
}

/**
 * A group as the list shows it: the core's view, its profile's name when
 * this device can read it, and how deep under its parents it sits.
 */
data class GroupRow(
    val view: GroupView,
    val name: String?,
    val depth: Int,
    val kind: GroupKind = GroupKind.GROUP,
    /** How much is new in the group since this phone last showed it, as the core counts it. */
    val unread: Int = 0,
) {
    /** Joined, and no member has approved this device yet: nothing to read. */
    val waiting: Boolean get() = !view.holdsKeys
}

/** A key request this device may approve, with the name of its group. */
data class PendingRow(
    val request: PendingRequestView,
    val groupName: String?,
    /** Whether the device asking is one of the person's own. */
    val own: Boolean = false,
    /** Who the device is of, by the name they go by in that group; none for someone who has no profile there yet. */
    val name: String? = null,
)

/** Something the shell itself will not do, said to the person as it is: a form that does not add up, a file that is no image. */
internal class Refusal(val reason: String) : Exception(reason)

/** Which of the three the app shows: the wait for the kept session, the sign-in, or the screens. */
enum class Stage { Restoring, SignIn, SignedIn }

/**
 * A step of signing in that could not reach the sign-in service: nothing
 * about the account was decided, and the same step can go again. The
 * sign-in screen says so and offers to try it again.
 */
enum class SignInStep {
    /** Starting the sign-in, before the browser. */
    Start,

    /** Taking the browser's code back to the service. */
    Finish,

    /** Asking who the kept session is, at the start. */
    Restore,
}

/** Everything the screens draw. */
data class UiState(
    val environment: String,
    val deviceKeyBackend: String,
    val restoring: Boolean = true,
    val signedIn: Boolean = false,
    val email: String? = null,
    val userId: Uuid? = null,
    val deviceId: Uuid = "",
    val fingerprint: String = "",
    /** What this device's pairing QR says, as the core gives it; a holder scans it to approve this device. */
    val pairingCode: String = "",
    val pairingQr: QrCode? = null,
    /** A step of the sign-in the sign-in service could not be reached for, until it goes. */
    val signInUnreachable: SignInStep? = null,
    val screen: Screen = Screen.Groups,
    val groups: List<GroupRow> = emptyList(),
    val pending: List<PendingRow> = emptyList(),
    /** The groups that are gone on the server and still held here, until the person forgets them. */
    val gone: List<GoneRow> = emptyList(),
    /** Writes of this phone the server refused for good, until the person has seen them. */
    val refused: List<RefusedRow> = emptyList(),
    val group: GroupState? = null,
    /** What a photo is resized to before it is uploaded from this phone, unless a group says otherwise. */
    val uploadQuality: UploadQuality = UploadQuality.DEFAULT,
    /** An export on its way to the share sheet. */
    val outgoing: Outgoing? = null,
    /** Whether this phone has a calendar of its own the app may mirror a group's into. */
    val canMirror: Boolean = false,
    /** Whether this phone has positioning the app may share a position from. */
    val canShare: Boolean = false,
    /** The groups this phone shares its position in, and until when: the notice every screen shows while there are any. */
    val sharing: List<SharingRow> = emptyList(),
    val busy: Boolean = false,
    /** The last sync could not reach the server: what the phone holds stays on the screen. */
    val offline: Boolean = false,
    /** What the last sync said went wrong, if anything. */
    val syncError: String? = null,
    val notice: String? = null,
) {
    val stage: Stage
        get() = when {
            restoring -> Stage.Restoring
            !signedIn -> Stage.SignIn
            else -> Stage.SignedIn
        }
}

/**
 * The screens' state and every call into the core (docs/01-deappje/
 * 01-architecture.md, "The shells"): the shell renders what the core
 * answers and does what only the platform can. Plain Kotlin with no Android
 * in it, so the feature suite drives it on the JVM over the in-memory
 * server exactly as the Compose screens do on a phone
 * (docs/01-deappje/03-testing.md, "Screens").
 *
 * Every operation is a suspend function that returns once the state shows
 * its result; the app launches them from the view model's scope. One gate
 * keeps them in order: a tap and the timer's sync never interleave their
 * state. The core holds its own lock around each call.
 *
 * The sections of a group are extension functions over this class, one
 * file per section.
 */
class AppModel(
    internal val core: Core,
    /** The deployment's origin, the prefix of an invite link as it is shared. */
    internal val origin: String,
    environment: String,
    deviceKeyBackend: String,
    /** The zone a moment is read in for the calendar. */
    internal val zone: java.time.ZoneId = java.time.ZoneId.systemDefault(),
    /** The platform's image codec; without one nothing is attached. */
    internal val images: ImageCodec? = null,
    /** What the shell itself remembers on this phone. */
    internal val preferences: Preferences = MemoryPreferences(),
    /** The time, for what a form starts from and when an invite ends. */
    internal val now: () -> Long = System::currentTimeMillis,
    /** The files this phone keeps as they are: its own attachments, and what it fetched to show. */
    internal val files: KeptFiles = MemoryFiles(),
    /** The phone's own calendar, for the mirror; without one no mirror is offered. */
    internal val phoneCalendar: PhoneCalendar? = null,
    /** A fresh id for what gets one inside an object (a poll's option). */
    internal val newId: () -> Uuid = { java.util.UUID.randomUUID().toString() },
    internal val log: (String) -> Unit = {},
    /** The phone's positioning, for sharing a position; without it none is offered. */
    internal val positioning: Positioning? = null,
) : WakeUpTarget {
    internal val mutable = MutableStateFlow(
        UiState(
            environment = environment,
            deviceKeyBackend = deviceKeyBackend,
            uploadQuality = UploadQuality.named(preferences.get(PREF_UPLOAD_QUALITY)) ?: UploadQuality.DEFAULT,
            canMirror = phoneCalendar != null,
            canShare = positioning != null,
        ),
    )
    val state: StateFlow<UiState> get() = mutable

    private val gate = Mutex()

    /** Done once [start] has run: a wake-up that starts the process waits for the session before it acts. */
    private val started = CompletableDeferred<Unit>()

    /** The sign-in the browser is out on, kept until it returns with the code. */
    private var loginStart: LoginStart? = null

    /** The browser's code, kept while the sign-in service cannot be reached to take it. */
    private var loginCode: String? = null

    /** The push token the platform handed over before the device was registered. */
    private var pushToken: Pair<String, String>? = null

    /** Whether this run of the app has told the server of the device (and its push token): done before the first sync that reaches it. */
    private var registered = false

    /** The kept session could not be checked yet (no network at the start): asked again at every refresh. */
    @Volatile private var awaitingSession = false

    /** Whether the app is on the screen: only then is what a section shows seen. A push that syncs behind the screen marks nothing. */
    @Volatile internal var visible = true

    /** An invite link the phone was opened with before anyone was signed in: joined once someone is. */
    private var openedLink: String? = null

    /** Guards what the note editor and the model share (Notes.kt): the editor types on the main thread while a save runs on another. */
    internal val noteLock = Any()

    /** The core's session the open note's editor saves from. */
    internal var noteSession: Uuid? = null

    /** What the editor holds of the open note, as far as the model knows: told as it is typed, and set when it takes a merged text. */
    internal var noteHeld: String? = null

    /** A merged text the editor was offered and has not answered yet. */
    internal var noteOffer: NoteOffer? = null

    /** Sessions the editor has moved on from, to be closed. */
    internal var staleSessions: List<Uuid> = emptyList()

    // ---- Signing in ----

    /** What the app does first: the device's own facts, then the kept session if it still signs in. */
    suspend fun start() = try {
        quiet {
            val fingerprint = core.fingerprint()
            val deviceId = core.deviceId()
            val pairingCode = core.pairingCode()
            mutable.update { it.copy(fingerprint = fingerprint, deviceId = deviceId, pairingCode = pairingCode, pairingQr = qrCode(pairingCode), gone = goneGroups(), refused = refusedWrites()) }
            restore()
        }
    } finally {
        started.complete(Unit)
    }

    /**
     * Who the kept session signs in as, as far as the phone knows
     * (`Core.knownSession`): the server's word when it answers, and
     * otherwise who it last said, so that without a network the app opens
     * on what the phone holds and writes go into the outbox. Nobody when
     * there is no session, or when the server says it is over. Only a
     * session the server never answered for cannot be known offline: the
     * app says so and asks again at the next refresh.
     */
    private suspend fun restore() {
        val known = try {
            core.knownSession()
        } catch (e: CoreException) {
            awaitingSession = true
            val step = if (unreachable(e)) SignInStep.Restore else null
            mutable.update { it.copy(restoring = false, offline = true, syncError = describe(e), signInUnreachable = step) }
            return
        }
        awaitingSession = false
        mutable.update { it.copy(signInUnreachable = null) }
        try {
            if (known != null) signedIn(known.identity.email, known.fresh) else mutable.update { it.copy(offline = false, syncError = null) }
        } finally {
            mutable.update { it.copy(restoring = false) }
        }
    }

    /** Starts the native sign-in; the answer is the URL the app opens in the system browser. */
    suspend fun signIn(): String? {
        var url: String? = null
        act {
            val start = signingIn(SignInStep.Start) { core.startLogin(RETURN_TO) } ?: return@act
            loginStart = start
            url = start.browserUrl
        }
        return url
    }

    /** The browser came back to deappje://auth with the code. */
    suspend fun finishLogin(code: String) = act {
        val start = loginStart
        if (start == null) {
            notice("The sign-in did not start in this app; try again.")
            return@act
        }
        loginCode = code
        val identity = signingIn(SignInStep.Finish) { core.finishLogin(start, code) } ?: return@act
        loginStart = null
        loginCode = null
        signedIn(identity.email, fresh = true)
    }

    /**
     * Tries again the step of the sign-in the sign-in service could not be
     * reached for: the start (the answer is the URL to open, as from
     * [signIn]), the browser's code, or the kept session.
     */
    suspend fun retrySignIn(): String? {
        when (mutable.value.signInUnreachable) {
            SignInStep.Finish -> loginCode?.let { finishLogin(it) }
            SignInStep.Restore -> refresh()
            SignInStep.Start, null -> return signIn()
        }
        return null
    }

    /**
     * One step of the sign-in. A sign-in service nobody answers for is no
     * failed login: nothing about the account was decided, so it is said
     * as out of reach, with the step kept to try again, and the answer is
     * none. Anything else it says is the failure it is.
     */
    private suspend fun <T> signingIn(step: SignInStep, call: suspend () -> T): T? {
        mutable.update { it.copy(signInUnreachable = null) }
        return try {
            call()
        } catch (e: CoreException.Api) {
            if (!unreachable(e)) throw e
            mutable.update { it.copy(signInUnreachable = step) }
            null
        }
    }

    /** Ends the session; the device, its key and its store stay. */
    suspend fun logout() = act {
        // Signing out stops sharing: the position is taken down for everyone, at once when the server answers,
        // and otherwise at the next sync of whoever signs in here.
        val sharing = core.sharing()
        if (sharing.isNotEmpty()) {
            for (share in sharing) core.stopSharing(share.groupId)
            try {
                core.sync()
            } catch (e: CoreException) {
                log("the sync before signing out did not go: ${describe(e)}")
            }
        }
        core.logout()
        signedOut()
    }

    /**
     * Deletes the person's account: the server takes them out of every
     * group (a group they were alone in goes with them, one they were the
     * only admin of gets another), forgets their devices, and this phone
     * holds nothing afterwards. The way back is a new account.
     */
    suspend fun deleteAccount() = act {
        val mirrored = preferences.keys(MIRROR_PREFIX).map { it.removePrefix(MIRROR_PREFIX) }
        core.deleteAccount()
        mirrored.forEach(::unmirror)
        for (key in preferences.keys("gone/")) preferences.set(key, null)
        files.forgetAll()
        dismissRefused()
        signedOut()
        mutable.update { it.copy(gone = emptyList()) }
        notice("Your account is deleted. This phone holds nothing of it any more.")
    }

    /** Back to the sign-in: nothing of the session stays on the screen, and no position is taken. */
    private fun signedOut() {
        if (positioning?.on == true) positioning.stop()
        synchronized(noteLock) {
            noteSession = null
            noteHeld = null
            noteOffer = null
            staleSessions = emptyList()
        }
        mutable.update {
            UiState(
                environment = it.environment,
                deviceKeyBackend = it.deviceKeyBackend,
                restoring = false,
                deviceId = it.deviceId,
                fingerprint = it.fingerprint,
                pairingCode = it.pairingCode,
                pairingQr = it.pairingQr,
                uploadQuality = it.uploadQuality,
                canMirror = it.canMirror,
                canShare = it.canShare,
                gone = it.gone,
            )
        }
    }

    /** What a sync the server refused as unauthenticated says of the session, once the sign-in service is asked. */
    private enum class Session {
        /** The service no longer knows the token: the app is back at the sign-in. */
        Ended,

        /** The service still knows it, or answered in a way that says nothing of it: the refusal stands as it is. */
        Known,

        /** The service cannot be reached: nobody can say the session ended. */
        Unknown,
    }

    /**
     * Whether the session is gone: the server refused a call as
     * unauthenticated and, asked, the sign-in service no longer knows the
     * token. Then the app is back at the sign-in and says why, instead of
     * failing every sync. While the sign-in service cannot be reached the
     * phone stays signed in on what it holds, offline, and asks again at
     * the next sync.
     */
    private suspend fun session(): Session {
        val identity = try {
            core.restoreSession()
        } catch (e: CoreException.Api) {
            if (unreachable(e)) return Session.Unknown
            return Session.Known
        } catch (e: CoreException.Login) {
            return Session.Known
        }
        if (identity != null) return Session.Known
        signedOut()
        notice("Your session has ended. Sign in again; this device and what it holds stay.")
        return Session.Ended
    }

    private suspend fun signedIn(email: String?, fresh: Boolean) {
        val userId = core.userId()
        mutable.update { it.copy(signedIn = true, email = email, userId = userId, restoring = false, offline = !fresh) }
        registered = false
        refreshNow()
        openedLink?.let { link ->
            openedLink = null
            joinNow(link)
        }
    }

    /** The platform's push token, now or whenever it changes; it goes to the server once the device is registered. */
    suspend fun pushToken(provider: String, token: String) = quiet {
        pushToken = provider to token
        if (mutable.value.signedIn) reaching { core.setPushToken(provider, token) }
    }

    /** The app came into view, or left it. */
    fun shown(visible: Boolean) {
        this.visible = visible
    }

    // ---- Keeping up ----

    /** What the foreground, the timer and a wake-up ask for: one sync, then every list re-read. */
    suspend fun refresh() {
        if (awaitingSession) {
            quiet { if (awaitingSession) restore() }
            return
        }
        if (!mutable.value.signedIn) return
        quiet { refreshNow() }
    }

    /** Runs [call]; an unreachable server is the offline state, not an error to show. */
    internal suspend fun reaching(call: suspend () -> Unit): Boolean = try {
        call()
        true
    } catch (e: CoreException.Api) {
        if (e.code != UNAVAILABLE) throw e
        mutable.update { it.copy(offline = true, syncError = describe(e)) }
        false
    }

    internal suspend fun refreshNow() = try {
        refreshing()
    } finally {
        // Whatever the sync did: a share past its end is not in what the core says is shared, so the notice
        // and the positioning follow even when the server cannot be reached.
        reloadSharing()
    }

    private suspend fun refreshing() {
        // What is being written in the note editor is saved first, so it goes out with this sync.
        flushNote()
        var report: SyncReport? = null
        val reached = try {
            reaching {
                // The server takes a sync from a device it knows: registering comes first, once per run of the app.
                // Until it can be heard the phone goes on as the device it already is, offline.
                if (!registered) {
                    core.registerDevice(PLATFORM)
                    pushToken?.let { (provider, token) -> core.setPushToken(provider, token) }
                    registered = true
                }
                report = core.sync()
            }
        } catch (e: CoreException.Api) {
            if (e.code == PERMISSION_DENIED) {
                when (session()) {
                    Session.Ended -> return
                    Session.Unknown -> {
                        // What is on the screen stays as it is: nothing else answers while the session is in doubt.
                        mutable.update { it.copy(offline = true, syncError = "The sign-in service cannot be reached.") }
                        return
                    }
                    Session.Known -> {}
                }
            }
            throw e
        }
        if (reached) {
            // Before the lists are read again: the names of what is gone are still in them.
            report?.let(::noteGone)
            report?.let { noteRefused(it) }
            // A part of the server out of reach is the offline state, as when none of it is: what the phone holds
            // stays on the screen and what is written waits. Anything else that did not go is said.
            val failures = report?.failures.orEmpty()
            val names = mutable.value.groups.associate { it.view.id to it.name }
            val said = failures.mapNotNull { describe(it, it.groupId?.let(names::get)) }.distinct()
            mutable.update {
                it.copy(
                    offline = failures.any { f -> f.kind is SyncFailureKind.Unreachable },
                    syncError = said.takeIf { s -> s.isNotEmpty() }?.joinToString(" "),
                )
            }
        }
        // The groups and the members come from the server when it answers and from what it last said when it does not.
        reloadLists()
        reaching { reloadMembers() }
        // And once more after it: what the sync brought of the open note is merged into what the editor shows.
        if (reached) flushNote()
        reloadGroup()
        mirrorCalendars()
        report?.let { answerFiles(it) }
        report?.let(::tell)
        report?.sharingEnded?.takeIf { it.isNotEmpty() }?.let(::tellSharingEnded)
    }

    /** What a sync found that a person must know. */
    private fun tell(report: SyncReport) {
        when {
            report.pinAlerts.isNotEmpty() ->
                notice("A known device offers another key: " + report.pinAlerts.joinToString { "${it.deviceId} (${it.offered})" })
            report.invalid.isNotEmpty() ->
                notice("A change of yours no longer fits and waits for you: " + report.invalid.joinToString { it.reason })
            report.editsDropped.isNotEmpty() ->
                notice("An edit of yours was dropped: what it changed was deleted meanwhile.")
        }
    }

    /**
     * The groups as far as the phone knows (`Core.knownGroups`): the
     * server's list when it answers, the last one it gave when it does
     * not, each with the caller's role, so a viewer is a viewer offline
     * too. The key requests are the server's alone: kept as they were
     * while it is out of reach.
     */
    private suspend fun reloadLists() {
        val known = core.knownGroups()
        val views = known.groups
        if (!known.fresh) mutable.update { it.copy(offline = true) }
        val named = views.map { g ->
            val profile = if (g.holdsKeys) core.readObject(g.id, core.groupProfileId(g.id))?.body as? ObjectBody.GroupProfile else null
            Triple(g, profile?.v1?.name?.takeIf { it.isNotBlank() }, profile?.v1?.kind ?: GroupKind.GROUP)
        }
        val groups = nested(named)
        var pending = mutable.value.pending
        if (known.fresh) {
            reaching {
                val me = mutable.value.userId
                pending = core.pendingKeyRequests().map { r ->
                    val group = groups.firstOrNull { it.view.id == r.groupId }
                    // Who asks, by the name they go by in that group, or in its parent when they have none there yet.
                    val name = listOfNotNull(r.groupId, group?.view?.parentGroupId).firstNotNullOfOrNull { g ->
                        (core.readObject(g, core.memberProfileId(g, r.userId))?.body as? ObjectBody.MemberProfile)?.v1?.displayName?.takeIf { it.isNotBlank() }
                    }
                    PendingRow(r, group?.name, r.userId == me, name)
                }
            }
        }
        val open = mutable.value.screen as? Screen.Group
        // A list the server just gave decides; one from memory only says what the phone last heard.
        if (open != null && known.fresh && groups.none { it.view.id == open.id }) {
            // Removed from it, or it was deleted: there is nothing left to show.
            mutable.update { it.copy(screen = Screen.Groups, group = null) }
        }
        mutable.update { it.copy(groups = groups, pending = pending) }
    }

    /** Every group with its subgroups right under it, in the order the server lists them. */
    private fun nested(groups: List<Triple<GroupView, String?, GroupKind>>): List<GroupRow> {
        val ids = groups.map { it.first.id }.toSet()
        val out = ArrayList<GroupRow>()
        fun place(parent: Uuid?, depth: Int) {
            for ((view, name, kind) in groups) {
                val under = view.parentGroupId?.takeIf { it in ids }
                if (under == parent) {
                    out.add(GroupRow(view, name, depth, kind))
                    place(view.id, depth + 1)
                }
            }
        }
        place(null, 0)
        return out
    }

    // ---- Groups ----

    /** A new group with its profile, or a subgroup of [parent]. */
    suspend fun createGroup(name: String, parent: Uuid? = null, kind: GroupKind = GroupKind.GROUP) = act {
        val id = core.createGroup(parent)
        core.createObject(id, null, ObjectBody.GroupProfile(GroupProfile(name.trim(), "", ByteArray(0), null, kind)))
        refreshNow()
    }

    /** Joins through a pasted link; a member of the group approves this device next. */
    suspend fun join(link: String) = act { joinNow(link) }

    /** An invite link the phone was asked to open: joined now, or right after the sign-in when nobody is signed in yet. */
    suspend fun openLink(link: String) = act {
        if (mutable.value.signedIn) {
            joinNow(link)
        } else {
            openedLink = link
            notice("Sign in to join the group this link invites you to.")
        }
    }

    private suspend fun joinNow(link: String) {
        core.join(link.trim())
        notice("Joined; waiting for a member to approve this device. Your code: ${mutable.value.fingerprint}")
        refreshNow()
    }

    /**
     * Approves a key request as this screen shows it: the core is handed the device, its code and the invite's
     * verdict back, and wraps only when the server still offers the same under the request. What it refuses is
     * said in words (Pairing.kt).
     */
    suspend fun approve(requestId: Uuid) = act {
        val shown = mutable.value.pending.firstOrNull { it.request.requestId == requestId }?.request
        var refusal: String? = null
        if (shown == null) {
            refusal = "That request is no longer waiting."
        } else {
            try {
                core.approveKeyRequest(shown.requestId, shown.deviceId, shown.fingerprint, shown.inviteVerified)
            } catch (e: ApprovalException) {
                refusal = approvalRefusal(e)
            }
        }
        refreshNow()
        refusal?.let { notice(it) }
    }

    /** Goes to [screen]; a group opens on its timeline, read from what the phone holds. */
    suspend fun open(screen: Screen) = quiet {
        flushNote()
        endNoteSessions()
        val group = (screen as? Screen.Group)?.let {
            GroupState(id = it.id, month = thisMonth(), uploadQuality = UploadQuality.named(preferences.get(groupQualityKey(it.id))))
        }
        mutable.update { it.copy(screen = screen, group = group) }
        reloadGroup()
        if (group != null) reaching { reloadMembers() }
        reloadGroup()
    }

    // ---- Wake-ups (core/AGENTS.md, "Wake-ups") ----

    override suspend fun sync() {
        started.await()
        refresh()
    }

    override suspend fun pendingKeyRequests() {
        started.await()
        if (!mutable.value.signedIn) return
        quiet { reloadLists() }
    }

    override suspend fun historyReady(requestId: Uuid, throughSeq: Long, complete: Boolean) {
        started.await()
        if (!mutable.value.signedIn) return
        quiet { core.historyReady(requestId, throughSeq, complete) }
    }

    // ---- Plumbing ----

    fun dismissNotice() = mutable.update { it.copy(notice = null) }

    /** Says something to the person once, as the notice every screen shows. */
    fun notice(text: String) = mutable.update { it.copy(notice = text) }

    /** One operation a tap asked for: in order, busy while it runs, its failure a notice. */
    internal suspend fun act(block: suspend () -> Unit) = gate.withLock {
        mutable.update { it.copy(busy = true) }
        try {
            attempt(block)
        } finally {
            mutable.update { it.copy(busy = false) }
        }
    }

    /** One operation nobody waits on: in order, its failure a notice. */
    internal suspend fun quiet(block: suspend () -> Unit) = gate.withLock { attempt(block) }

    private suspend fun attempt(block: suspend () -> Unit) {
        try {
            block()
        } catch (e: CoreException) {
            notice(describe(e))
        } catch (e: Refusal) {
            notice(e.reason)
        }
    }

    companion object {
        /** What `register_device` is told, and `device.platform` holds. */
        const val PLATFORM = "android"

        /** The URL the browser returns to (AndroidManifest.xml). */
        const val RETURN_TO = "deappje://auth"

        private const val UNAVAILABLE = "unavailable"
        private const val PERMISSION_DENIED = "permission_denied"

        /** A server nobody answers for: the network, or a part of the server down. */
        private fun unreachable(e: CoreException): Boolean = e is CoreException.Api && e.code == UNAVAILABLE

        fun describe(e: CoreException): String = when (e) {
            is CoreException.Api -> if (e.code == UNAVAILABLE) "The server cannot be reached." else "The server said ${e.code}: ${e.detail}"
            is CoreException.NotSignedIn -> "Sign in first."
            is CoreException.NoKey -> "This device holds no key of that group yet."
            is CoreException.Invalid -> e.reason
            is CoreException.Forbidden -> e.reason
            is CoreException.Unknown -> "That object is not on this device."
            is CoreException.Login -> "Sign-in failed: ${e.detail}"
            is CoreException.Link -> "That is not an invite link."
            is CoreException.Crypto -> e.detail
            is CoreException.Pin -> "Device ${e.deviceId} offers another key than before."
            is CoreException.NewerObject -> "This was changed in a newer version of deappje. Update the app to edit it."
        }

        /**
         * A part of a sync that did not go, in plain words, with the group it
         * was for; none for a server out of reach, which is the offline state
         * and no error. Nothing was lost in any of them: what waits stays in
         * the outbox.
         */
        fun describe(failure: SyncFailure, groupName: String?): String? {
            val group = groupName ?: if (failure.groupId != null) "a group" else null
            return when (val kind = failure.kind) {
                is SyncFailureKind.Unreachable -> null
                is SyncFailureKind.ServerFailed ->
                    "The server ran into a problem" + group?.let { " with $it" }.orEmpty() + "; the app tries again by itself."
                is SyncFailureKind.Refused ->
                    "The server refused this phone" + group?.let { " in $it" }.orEmpty() + ": ${kind.detail.trimEnd('.')}."
                is SyncFailureKind.NoKey ->
                    "This phone has no key" + group?.let { " for $it" }.orEmpty() + " yet; a member's phone sends it once this one is approved."
                is SyncFailureKind.Other ->
                    "Syncing" + group?.let { " $it" }.orEmpty() + " did not work: ${kind.detail.trimEnd('.')}."
            }
        }
    }
}
