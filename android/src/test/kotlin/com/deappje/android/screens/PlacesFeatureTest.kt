package com.deappje.android.screens

import com.deappje.android.HostCoreTest
import com.deappje.android.World
import com.deappje.android.addMember
import com.deappje.android.app
import com.deappje.android.body
import com.deappje.android.model.Screen
import com.deappje.android.model.Section
import com.deappje.android.model.VenueForm
import com.deappje.android.model.comment
import com.deappje.android.model.deleteVenue
import com.deappje.android.model.form
import com.deappje.android.model.isWebAddress
import com.deappje.android.model.react
import com.deappje.android.model.saveVenue
import com.deappje.android.model.showSection
import com.deappje.android.model.title
import com.deappje.android.newGroup
import com.deappje.android.ofType
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import uniffi.deappje_core.Geo
import uniffi.deappje_core.ObjectBody
import uniffi.deappje_core.Venue
import uniffi.deappje_core.VenueCategory

/** Feature suite, "Screens": places, a list by category and no map (docs/01-deappje/07-shells.md). */
class PlacesFeatureTest : HostCoreTest() {
    private val world = World(24)

    @Test
    fun `a venue's link opens only when it is a web address`() {
        for (web in listOf("https://example.com/menu", "http://example.com", "  HTTPS://Example.com/a?b=c "))
            assertTrue(web, isWebAddress(web))
        // What a member could write to make the card start something else on the phone.
        for (other in listOf("tel:+31201234567", "intent://scan/#Intent;scheme=zxing;end", "file:///sdcard/x", "javascript:alert(1)", "market://details?id=x", "deappje://join/abc", "content://media/1", "https://", "example.com", ""))
            assertFalse(other, isWebAddress(other))
    }

    @Test
    fun `F84 places - venues by category, adding one shows it, a comment and a reaction under it`() = runBlocking {
        val (userA, userB) = world.users()
        val a = world.phone(userA)
        val b = world.phone(userB)
        val g = newGroup(a, "Us")
        addMember(a, b, g)
        val appA = app(a)
        val appB = app(b)
        for (app in listOf(appA, appB)) {
            app.open(Screen.Group(g))
            app.showSection(Section.Map)
        }
        fun places() = appA.state.value.group!!.places

        // Adding one shows it, under its category.
        appA.saveVenue(null, VenueForm(" The Pub ", VenueCategory.PUB, "1 High Street", "https://pub.example", "quiet on Mondays"))
        assertEquals(listOf(VenueCategory.PUB), places().map { it.category })
        val pub = places()[0].venues.single()
        assertEquals(listOf("The Pub", "1 High Street", "https://pub.example", "quiet on Mondays"), listOf(pub.name, pub.address, pub.url, pub.notes))
        // A place needs a name: said in the form, and refused before anything is written.
        assertEquals("The place needs a name.", VenueForm(" ").problem)
        appA.saveVenue(null, VenueForm(" "))
        assertEquals("The place needs a name.", appA.state.value.notice)
        assertEquals(1, ofType<ObjectBody.Venue>(a, g).size)
        appA.dismissNotice()

        // Venues by category, in the one order of the categories, by name within one.
        appA.saveVenue(null, VenueForm("Zum Fass", VenueCategory.BAR))
        appA.saveVenue(null, VenueForm("the Anchor", VenueCategory.PUB))
        appA.saveVenue(null, VenueForm("Chez Nous", VenueCategory.RESTAURANT))
        appA.saveVenue(null, VenueForm("The lake", VenueCategory.OTHER))
        assertEquals(listOf("Bars", "Pubs", "Restaurants", "Other places"), places().map { it.category.title() })
        assertEquals(listOf("the Anchor", "The Pub"), places()[1].venues.map { it.name })
        appB.refresh()
        assertEquals(places(), appB.state.value.group!!.places)

        // A comment and a reaction under it, from the other member, seen here.
        appB.comment(pub.id, "good beer")
        appB.react(pub.id, "🍺")
        appA.refresh()
        val seen = places()[1].venues.first { it.id == pub.id }
        assertEquals(listOf("good beer" to false), seen.comments.map { it.text to it.own })
        assertEquals(listOf("🍺" to false), seen.reactions.map { it.emoji to it.own })
        appA.react(pub.id, "👍")
        assertEquals(listOf("👍" to true, "🍺" to false), places()[1].venues.first { it.id == pub.id }.reactions.map { it.emoji to it.own })

        // Edit: the form opens with what the venue has; a change of category moves it.
        assertEquals(VenueForm("The Pub", VenueCategory.PUB, "1 High Street", "https://pub.example", "quiet on Mondays"), seen.form())
        // Where it is can be typed as coordinates, until there is a map to pick it on; numbers off the map are refused in the form.
        assertEquals("A position is a latitude between -90 and 90 and a longitude between -180 and 180.", seen.form().copy(latitude = "91", longitude = "4.9").problem)
        assertEquals("A position is a latitude between -90 and 90 and a longitude between -180 and 180.", seen.form().copy(latitude = "52.37").problem)
        appA.saveVenue(pub.id, seen.form().copy(latitude = "52.37", longitude = " 4,9 "))
        assertEquals(Geo(52.37, 4.9), places()[1].venues.first { it.id == pub.id }.geo)
        appA.saveVenue(pub.id, places()[1].venues.first { it.id == pub.id }.form().copy(category = VenueCategory.BAR, notes = "loud on Fridays"))
        assertEquals(listOf("The Pub", "Zum Fass"), places()[0].venues.map { it.name })
        assertEquals(listOf("the Anchor"), places()[1].venues.map { it.name })
        assertEquals(Venue("The Pub", VenueCategory.BAR, "1 High Street", Geo(52.37, 4.9), "https://pub.example", "loud on Fridays"), body<ObjectBody.Venue>(a.core.readObject(g, pub.id)).v1)
        // What was said about it moved with it.
        assertEquals(1, places()[0].venues[0].comments.size)

        // Delete takes what was said along, on the other phone too.
        appA.deleteVenue(pub.id)
        assertEquals(listOf("Zum Fass"), places()[0].venues.map { it.name })
        appB.refresh()
        assertEquals(places(), appB.state.value.group!!.places)
        assertTrue(ofType<ObjectBody.Comment>(b, g).isEmpty())
        assertTrue(ofType<ObjectBody.Reaction>(b, g).isEmpty())
    }
}
