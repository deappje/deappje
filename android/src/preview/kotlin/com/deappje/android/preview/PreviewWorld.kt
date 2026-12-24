package com.deappje.android.preview

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.util.Log
import com.deappje.android.MemorySecrets
import com.deappje.android.MemoryStorage
import com.deappje.android.SeededRandom
import com.deappje.android.calendar.ProviderCalendar
import com.deappje.android.location.PlatformPositioning
import com.deappje.android.media.BitmapCodec
import com.deappje.android.model.AppModel
import com.deappje.android.model.EventForm
import com.deappje.android.model.ExpenseForm
import com.deappje.android.model.Fix
import com.deappje.android.model.MemoryPositioning
import com.deappje.android.model.MemoryPreferences
import com.deappje.android.model.Picked
import com.deappje.android.model.PollForm
import com.deappje.android.model.Positioning
import com.deappje.android.model.Screen
import com.deappje.android.model.Section
import com.deappje.android.model.ShareFor
import com.deappje.android.model.VenueForm
import com.deappje.android.model.addItem
import com.deappje.android.model.addPhotos
import com.deappje.android.model.addSettlement
import com.deappje.android.model.addTicketShare
import com.deappje.android.model.closeNote
import com.deappje.android.model.comment
import com.deappje.android.model.createAlbum
import com.deappje.android.model.createList
import com.deappje.android.model.createNote
import com.deappje.android.model.createPoll
import com.deappje.android.model.createPool
import com.deappje.android.model.draftNote
import com.deappje.android.model.editItem
import com.deappje.android.model.locationFix
import com.deappje.android.model.openPool
import com.deappje.android.model.post
import com.deappje.android.model.react
import com.deappje.android.model.saveEvent
import com.deappje.android.model.saveExpense
import com.deappje.android.model.saveProfile
import com.deappje.android.model.saveVenue
import com.deappje.android.model.sendMessage
import com.deappje.android.model.setCover
import com.deappje.android.model.setRole
import com.deappje.android.model.shareLocation
import com.deappje.android.model.showSection
import com.deappje.android.model.toggleItem
import com.deappje.android.model.vote
import com.deappje.android.shell.SoftwareDeviceKey
import java.io.ByteArrayOutputStream
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.launch
import uniffi.deappje_core.AnswerKind
import uniffi.deappje_core.Birthday
import uniffi.deappje_core.Clock
import uniffi.deappje_core.Core
import uniffi.deappje_core.ExpenseKind
import uniffi.deappje_core.GroupKind
import uniffi.deappje_core.ModelServer
import uniffi.deappje_core.PollKind
import uniffi.deappje_core.Split
import uniffi.deappje_core.Uuid
import uniffi.deappje_core.VenueCategory

/** The seeded world as the screens need it: the group, as its admin sees it and as its viewer does. */
class Seeded(val me: AppModel, val viewer: AppModel, val group: Uuid)

/**
 * A clock the seed moves: what it writes is spread over the last three
 * days, so the screens show times that differ. Once the group is made it
 * is the phone's own clock.
 */
private class PreviewClock(private var now: Long) : Clock {
    @Volatile var live = false

    @Synchronized override fun nowMs(): Long {
        now = if (live) maxOf(now + 1, System.currentTimeMillis()) else now + 1
        return now
    }

    @Synchronized fun advance(ms: Long) {
        now = minOf(now + ms, System.currentTimeMillis() - 60_000)
    }
}

/**
 * The preview's world: the core's in-memory server (`ModelServer`, the
 * same the feature suite runs over) with three people's phones on it, and
 * the app's model over the first one's core. Made once per process.
 */
object PreviewWorld {
    val ready = MutableStateFlow<Seeded?>(null)
    val failure = MutableStateFlow<String?>(null)
    val asViewer = MutableStateFlow(false)

    private const val ORIGIN = "https://preview.invalid"
    private const val HOUR = 3_600_000L
    private var started = false

    @Synchronized fun start(context: Context) {
        if (started) return
        started = true
        this.context = context
        scope.launch {
            try {
                ready.value = seed()
            } catch (e: Exception) {
                Log.e("deappje-preview", "the seed failed", e)
                failure.value = e.toString()
            }
        }
    }

    private val clock = PreviewClock(System.currentTimeMillis() - 72 * HOUR)
    private val server = ModelServer.open(ORIGIN, ByteArray(32) { 42 })
    private var phones = 0

    private suspend fun core(user: Uuid): Core {
        val n = ++phones
        val secrets = MemorySecrets()
        val random = SeededRandom(1_000L + n)
        val core = Core(server, MemoryStorage(), secrets, SoftwareDeviceKey.keptOrMinted(secrets, random), random, clock, ORIGIN)
        server.signIn("tok-$n", user)
        core.setSessionToken("tok-$n")
        return core
    }

    /** Takes the network away from every phone of the preview, or gives it back. */
    fun offline(on: Boolean) = server.setOffline(on)

    /** What the refused-writes dialog is shown with: one of each kind, as a sync would name them. */
    val refusedSample = MutableStateFlow(false)

    private val cores = HashMap<AppModel, Core>()

    private fun AppModel.coreOf(): Core = cores.getValue(this)

    private suspend fun model(core: Core, positioning: Positioning? = null): AppModel =
        AppModel(
            core, ORIGIN, "preview", "software X25519 (the preview's)",
            images = BitmapCodec, preferences = MemoryPreferences(), now = clock::nowMs, phoneCalendar = ProviderCalendar(context),
            positioning = positioning,
        ).also {
            cores[it] = core
            it.start()
        }

    private lateinit var context: Context

    /** The first phone's model, which the emulator's own positioning hands its fixes to. */
    private lateinit var first: AppModel

    private suspend fun seed(): Seeded {
        val (anna, bob, carol) = Triple(user(1), user(2), user(3))
        val mine = core(anna)
        // The first phone shares from the emulator's positioning, the app's own service (`adb emu geo fix` moves it);
        // the second one's position is made up.
        val me = model(mine, PlatformPositioning(context) { block -> run(first, block) }).also { first = it }
        val theirs = model(core(bob), MemoryPositioning())
        val viewer = model(core(carol))

        // The group, and the other two joining through invites the first one approves.
        me.createGroup("Family")
        val g = me.state.value.groups.single().view.id
        me.open(Screen.Group(g))
        for (other in listOf(theirs, viewer)) {
            val link = mine.createInvite(g, "member", 0L, 0)
            me.refresh()
            other.join(ORIGIN + link)
            me.refresh()
            me.state.value.pending.forEach { me.approve(it.request.requestId) }
            other.refresh()
            other.open(Screen.Group(g))
        }
        me.saveProfile("Anna", Birthday(11u, 12u, 1990u))
        theirs.saveProfile("Bob", Birthday(LocalDate.now().plusDays(3).monthValue.toUInt(), LocalDate.now().plusDays(3).dayOfMonth.toUInt(), null))
        viewer.saveProfile("Carol", null)
        clock.advance(2 * HOUR)

        // Timeline: posts with photos, comments and reactions.
        me.post("We made it to the lake. The water is freezing and nobody cares.", listOf(picture(1600, 1200, 0xFF2E7D9A.toInt(), "lake"), picture(1200, 1600, 0xFF4CAF50.toInt(), "forest")))
        theirs.refresh()
        viewer.refresh()
        val trip = theirs.state.value.group!!.posts.first().id
        theirs.comment(trip, "Save me a spot by the fire.")
        theirs.react(trip, "👍")
        viewer.react(trip, "👍")
        viewer.comment(trip, "Photos or it did not happen. Oh, there they are.")
        clock.advance(3 * HOUR)
        theirs.post("Who has the big tent? I only found poles.")
        me.refresh()
        me.react(me.state.value.group!!.posts.first().id, "😂")

        // Chat: a few messages, a reply, a photo.
        for (app in listOf(me, theirs, viewer)) app.showSection(Section.Chat)
        me.sendMessage("Dinner at ours on Friday?")
        theirs.refresh()
        val dinner = theirs.state.value.group!!.chat.last().id
        theirs.sendMessage("Yes. I will bring dessert.", replyTo = dinner)
        viewer.refresh()
        viewer.sendMessage("Count me in, this is the cake from last time", photos = listOf(picture(1000, 1000, 0xFFE91E63.toInt(), "cake")))
        me.refresh()
        me.sendMessage("Seven it is.")
        clock.advance(2 * HOUR)

        // Photos: an album with photos and a cover, and one without either.
        for (app in listOf(me, theirs, viewer)) app.showSection(Section.Photos)
        me.createAlbum("Summer at the lake")
        val album = me.state.value.group!!.albums.single().id
        me.addPhotos(album, listOf(picture(1600, 1200, 0xFF1565C0.toInt(), "boat"), picture(1600, 1200, 0xFFF9A825.toInt(), "sunset"), picture(1200, 1600, 0xFF6D4C41.toInt(), "cabin")))
        theirs.refresh()
        theirs.addPhotos(album, listOf(picture(1600, 1200, 0xFF00897B.toInt(), "swim")))
        me.refresh()
        me.setCover(album, me.state.value.group!!.albums.single().photos[1].id)
        theirs.createAlbum("Winter")
        theirs.comment(theirs.state.value.group!!.albums.first { it.photos.isNotEmpty() }.photos.first().id, "Best day of the year.")
        clock.advance(4 * HOUR)

        // Lists: items in order, one ticked, one for someone and by a day.
        for (app in listOf(me, theirs, viewer)) app.showSection(Section.Lists)
        me.createList("Friday's dinner")
        val list = me.state.value.group!!.lists.single().id
        for (item in listOf("Potatoes", "Cream", "A lot of garlic", "Candles")) me.addItem(list, item)
        theirs.refresh()
        val items = theirs.state.value.group!!.lists.single().items
        theirs.toggleItem(items[0].id)
        theirs.editItem(items[3].id, "Candles", bob, LocalDate.now().plusDays(2).toEpochDay() * 86_400_000L)

        // Notes.
        for (app in listOf(me, theirs, viewer)) app.showSection(Section.Notes)
        me.createNote("House rules")
        me.draftNote("1. Shoes off.\n2. Whoever cooks does not wash up.\n3. The good chair is first come, first served.\n")
        me.closeNote()
        theirs.createNote("Packing list")
        theirs.draftNote("Tent (poles AND cloth)\nStove\nCards\n")
        theirs.closeNote()
        clock.advance(5 * HOUR)

        // Calendar: a timed event, days off, something every year.
        val zone = ZoneId.systemDefault()
        val today = Instant.ofEpochMilli(System.currentTimeMillis()).atZone(zone).toLocalDate()
        me.saveEvent(null, EventForm("Dinner at ours", today.plusDays(2).atTime(19, 0), today.plusDays(2).atTime(22, 30), location = "Anna's place"))
        theirs.saveEvent(null, EventForm("Cabin weekend", today.plusDays(8).atStartOfDay(), today.plusDays(10).atStartOfDay(), allDay = true, location = "The lake"))
        me.saveEvent(null, EventForm("Grandma's birthday", today.plusDays(5).withYear(1950).atStartOfDay(), today.plusDays(5).withYear(1950).atStartOfDay(), allDay = true, yearly = true))

        // Polls: a choice and dates, with answers.
        for (app in listOf(me, theirs, viewer)) app.showSection(Section.Polls)
        me.createPoll(PollForm("Where do we eat on Saturday?", choices = listOf("The Italian place", "Home, with takeaway", "The new ramen bar")))
        me.createPoll(PollForm("When can everyone do the cabin?", PollKind.DATES, slotsMs = listOf(8, 15, 22).map { today.plusDays(it.toLong()).atTime(10, 0).atZone(zone).toInstant().toEpochMilli() }, multi = true))
        theirs.refresh()
        viewer.refresh()
        val where = theirs.state.value.group!!.polls.last()
        val dates = theirs.state.value.group!!.polls.first()
        theirs.vote(where.id, where.options[2].id)
        viewer.vote(where.id, where.options[2].id)
        me.refresh()
        me.vote(where.id, where.options[0].id)
        theirs.vote(dates.id, dates.options[0].id, AnswerKind.YES)
        theirs.vote(dates.id, dates.options[1].id, AnswerKind.MAYBE)
        viewer.vote(dates.id, dates.options[0].id, AnswerKind.YES)
        viewer.vote(dates.id, dates.options[2].id, AnswerKind.NO)
        clock.advance(6 * HOUR)

        // Money: the general pool with the three splits and a payment, and a pool of its own with tickets.
        for (app in listOf(me, theirs, viewer)) app.showSection(Section.Money)
        val general = me.state.value.group!!.pools.first().id
        val all = listOf(anna, bob, carol)
        me.saveExpense(general, null, ExpenseForm("Groceries for the lake", 8_455, "EUR", anna, all.map { it to 0L }, Split.EQUAL, date = today.minusDays(2)))
        theirs.saveExpense(general, null, ExpenseForm("Petrol", 6_000, "EUR", bob, listOf(anna to 1L, bob to 2L, carol to 1L), Split.WEIGHTS, date = today.minusDays(2)))
        viewer.saveExpense(general, null, ExpenseForm("Firewood and marshmallows", 2_350, "EUR", carol, listOf(anna to 1_000L, bob to 1_350L), Split.EXACT, date = today.minusDays(1)))
        theirs.addSettlement(general, bob, anna, 1_500, "EUR", today.minusDays(1))
        me.createPool("Concert in March")
        val concert = me.state.value.group!!.pools.first { !it.general }.id
        me.saveExpense(concert, null, ExpenseForm("Three tickets", 13_500, "EUR", anna, all.map { it to 0L }, kind = ExpenseKind.TICKET, date = today))
        me.openPool(concert)
        val tickets = me.state.value.group!!.pool!!.expenses.single().id
        me.addTicketShare(tickets, anna, file = picture(600, 900, 0xFF37474F.toInt(), "ticket"))
        me.addTicketShare(tickets, bob)
        me.addTicketShare(tickets, null, "Carol's sister")
        me.openPool(null)

        // Map: recommendations in a few categories.
        for (app in listOf(me, theirs, viewer)) app.showSection(Section.Map)
        me.saveVenue(null, VenueForm("The Anchor", VenueCategory.PUB, "12 Harbour Street", "https://example.com/anchor", "Quiet on Mondays, quiz on Thursdays."))
        theirs.saveVenue(null, VenueForm("Ramen Ya", VenueCategory.RESTAURANT, "3 Market Square", "", "Get the spicy one."))
        viewer.saveVenue(null, VenueForm("Bar Luna", VenueCategory.BAR, "", "", ""))
        me.refresh()
        theirs.refresh()
        val anchor = theirs.state.value.group!!.places.flatMap { it.venues }.first { it.name == "The Anchor" }.id
        theirs.comment(anchor, "The fish and chips are worth the walk.")
        theirs.react(anchor, "🍺")

        // A side chat, for two of the three.
        me.createGroup("A present for Bob", parent = g, kind = GroupKind.CHAT)
        me.open(Screen.Group(g))

        // A group that is gone: one the first one was in until its admin deleted it. The phone still holds it.
        theirs.createGroup("The old flat")
        val flat = theirs.state.value.groups.first { it.name == "The old flat" }.view.id
        theirs.open(Screen.Group(flat))
        theirs.post("Who still has a key?")
        val way = theirs.coreOf().createInvite(flat, "member", 0L, 0)
        theirs.refresh()
        me.join(ORIGIN + way)
        theirs.refresh()
        theirs.state.value.pending.forEach { theirs.approve(it.request.requestId) }
        me.refresh()
        theirs.coreOf().deleteGroup(flat)
        theirs.open(Screen.Group(g))
        me.refresh()
        me.dismissNotice()

        // Someone waiting on Approvals: a second phone of the first one's, which came through no invite.
        val second = core(anna)
        second.restoreSession()
        second.registerDevice("android")
        second.sync()

        // Carol reads only from here on: what the screens offer a viewer.
        me.setRole(carol, "viewer")
        clock.advance(72 * HOUR)
        clock.live = true

        // Bob shares his position for the next 8 hours, from a made-up place: the others' members page says so.
        theirs.open(Screen.Group(g))
        theirs.shareLocation(ShareFor.EightHours)
        theirs.locationFix(Fix(52.3731, 4.8922, 12.0, clock.nowMs()))
        for (app in listOf(theirs, viewer, me)) app.refresh()
        me.open(Screen.Groups)
        viewer.open(Screen.Groups)
        return Seeded(me, viewer, g)
    }

    private fun user(n: Int): Uuid = "10000000-0000-4000-8000-%012x".format(n)

    /** A picture to attach: a colour, a few shapes and a word, as a JPEG file. */
    private fun picture(width: Int, height: Int, color: Int, label: String): Picked = Picked(jpeg(width, height, color, label), "$label.jpg", "image/jpeg")

    private fun jpeg(width: Int, height: Int, color: Int, label: String): ByteArray {
        val bitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(bitmap)
        canvas.drawColor(color)
        val paint = Paint(Paint.ANTI_ALIAS_FLAG)
        paint.color = Color.argb(70, 255, 255, 255)
        canvas.drawCircle(width * 0.72f, height * 0.3f, minOf(width, height) * 0.22f, paint)
        canvas.drawRect(0f, height * 0.7f, width.toFloat(), height.toFloat(), paint)
        paint.color = Color.WHITE
        paint.textSize = minOf(width, height) * 0.14f
        canvas.drawText(label, width * 0.08f, height * 0.9f, paint)
        val out = ByteArrayOutputStream()
        bitmap.compress(Bitmap.CompressFormat.JPEG, 88, out)
        bitmap.recycle()
        return out.toByteArray()
    }
}
