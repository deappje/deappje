package com.deappje.android.calendar

import android.content.ContentUris
import android.content.ContentValues
import android.content.Context
import android.net.Uri
import android.provider.CalendarContract
import android.provider.CalendarContract.Calendars
import android.provider.CalendarContract.Events
import com.deappje.android.model.MirrorEntry
import com.deappje.android.model.PhoneCalendar
import java.util.TimeZone

/**
 * The phone's calendar through the calendar provider: the platform's side
 * of the mirror (docs/01-deappje/01-architecture.md, "The shells", "System
 * calendar"). One local calendar per group under an account of the app's
 * own, which no service syncs anywhere; an entry is found again by the
 * core's key, kept in the event's sync id. The calendars are read-only in
 * the phone's calendar app: they are a mirror, and a change made there
 * would be lost. What is mirrored and when is the model's (model/Calendar.kt).
 *
 * Every call needs the calendar permissions; without them the provider
 * throws a SecurityException, which the model takes for the mirror being off.
 */
class ProviderCalendar(private val context: Context) : PhoneCalendar {
    private val resolver get() = context.contentResolver

    /** A row written as the account's own sync adapter: the only way to make a calendar, and to write and truly delete by sync id. */
    private fun own(uri: Uri): Uri = uri.buildUpon()
        .appendQueryParameter(CalendarContract.CALLER_IS_SYNCADAPTER, "true")
        .appendQueryParameter(Calendars.ACCOUNT_NAME, ACCOUNT)
        .appendQueryParameter(Calendars.ACCOUNT_TYPE, CalendarContract.ACCOUNT_TYPE_LOCAL)
        .build()

    private fun calendarId(groupId: String): Long? =
        resolver.query(
            Calendars.CONTENT_URI,
            arrayOf(Calendars._ID),
            "${Calendars.ACCOUNT_NAME} = ? AND ${Calendars.ACCOUNT_TYPE} = ? AND ${Calendars.NAME} = ?",
            arrayOf(ACCOUNT, CalendarContract.ACCOUNT_TYPE_LOCAL, groupId),
            null,
        )?.use { if (it.moveToFirst()) it.getLong(0) else null }

    private fun calendar(groupId: String, groupName: String): Long {
        val values = ContentValues().apply {
            put(Calendars.CALENDAR_DISPLAY_NAME, groupName)
        }
        calendarId(groupId)?.let { id ->
            resolver.update(own(ContentUris.withAppendedId(Calendars.CONTENT_URI, id)), values, null, null)
            return id
        }
        values.apply {
            put(Calendars.ACCOUNT_NAME, ACCOUNT)
            put(Calendars.ACCOUNT_TYPE, CalendarContract.ACCOUNT_TYPE_LOCAL)
            put(Calendars.NAME, groupId)
            put(Calendars.OWNER_ACCOUNT, ACCOUNT)
            put(Calendars.CALENDAR_ACCESS_LEVEL, Calendars.CAL_ACCESS_READ)
            put(Calendars.CALENDAR_COLOR, COLOR)
            put(Calendars.CALENDAR_TIME_ZONE, TimeZone.getDefault().id)
            put(Calendars.VISIBLE, 1)
            put(Calendars.SYNC_EVENTS, 1)
        }
        val made = resolver.insert(own(Calendars.CONTENT_URI), values) ?: error("the phone's calendar took no new calendar")
        return ContentUris.parseId(made)
    }

    override fun entries(groupId: String): Map<String, MirrorEntry> {
        val id = calendarId(groupId) ?: return emptyMap()
        val found = HashMap<String, MirrorEntry>()
        resolver.query(
            Events.CONTENT_URI,
            arrayOf(Events._SYNC_ID, Events.TITLE, Events.ALL_DAY, Events.DTSTART, Events.DTEND, Events.EVENT_LOCATION),
            "${Events.CALENDAR_ID} = ? AND ${Events.DELETED} = 0",
            arrayOf(id.toString()),
            null,
        )?.use { rows ->
            while (rows.moveToNext()) {
                val key = rows.getString(0) ?: continue
                found[key] = MirrorEntry(key, rows.getString(1).orEmpty(), rows.getInt(2) == 1, rows.getLong(3), rows.getLong(4), rows.getString(5).orEmpty())
            }
        }
        return found
    }

    override fun write(groupId: String, groupName: String, entry: MirrorEntry) {
        val id = calendar(groupId, groupName)
        val values = ContentValues().apply {
            put(Events.CALENDAR_ID, id)
            put(Events._SYNC_ID, entry.key)
            put(Events.TITLE, entry.title)
            put(Events.ALL_DAY, if (entry.allDay) 1 else 0)
            put(Events.DTSTART, entry.startsMs)
            put(Events.DTEND, entry.endsMs)
            // An all-day entry is days, which the provider wants said in UTC.
            put(Events.EVENT_TIMEZONE, if (entry.allDay) "UTC" else TimeZone.getDefault().id)
            put(Events.EVENT_LOCATION, entry.location)
        }
        val updated = resolver.update(own(Events.CONTENT_URI), values, "${Events.CALENDAR_ID} = ? AND ${Events._SYNC_ID} = ?", arrayOf(id.toString(), entry.key))
        if (updated == 0) resolver.insert(own(Events.CONTENT_URI), values)
    }

    override fun remove(groupId: String, key: String) {
        val id = calendarId(groupId) ?: return
        resolver.delete(own(Events.CONTENT_URI), "${Events.CALENDAR_ID} = ? AND ${Events._SYNC_ID} = ?", arrayOf(id.toString(), key))
    }

    override fun drop(groupId: String) {
        val id = calendarId(groupId) ?: return
        resolver.delete(own(ContentUris.withAppendedId(Calendars.CONTENT_URI, id)), null, null)
    }

    private companion object {
        /** The local account the group calendars are under: its name is what the phone's calendar app lists them by. */
        const val ACCOUNT = "deappje"

        /** The calendars' colour in the phone's calendar app: the theme's primary. */
        const val COLOR = 0xFF6750A4.toInt()
    }
}
