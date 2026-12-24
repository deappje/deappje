# The map: the project's own tiles, drawn on the device

Round 25 (2026-11-05). Places (`06-object-types.md`, type 80; `07-shells.md`, "Group:
Places") gets a map, and nothing outside the project learns where a group's places are.
`01-architecture.md` already puts map tiles and geocoding on the client; this file says
how. Since round 26 (2026-11-06) the section is the Map, and it also shows where the
group's members are for as long as they choose ("Live location"). No message, table or
nanoservice is added; the one change on the server is a field on the relay's push.

## Why not a map that is already there

A map is drawn from tiles, small squares fetched as the user pans and zooms, and whoever
serves them sees which squares a device asks for. Around a venue that is a street-level
answer to "where does this group go". Apple's MapKit, Google's SDK and the public
OpenStreetMap tile servers all learn it, and none of them lets a user restyle the map
beyond a few presets. So no shell embeds a third party's map, and no shell asks a third
party for a font, an icon or an address either.

## Decisions

| # | Decision | Rationale |
|---|---|---|
| M1 | The tiles are OpenStreetMap vector tiles in the Protomaps basemap schema (version 4), cut from a Protomaps daily planet build. Nothing is generated from raw OpenStreetMap data. | A planet build is one PMTiles archive (about 120 GB, zooms 0 to 15) that `pmtiles extract` cuts by bounding box over range requests, so a region costs a download of that region. The Rust tools that generate tiles from raw data are at version 0.1; the mature ones are Planetiler (Java) and tilemaker (C++), a fallback if the schema ever has to be the project's own. |
| M2 | Coverage is a fixed grid of cells: one archive per tile of the cell zoom, holding zooms 7 to 14 of that square, plus one `world` archive with zooms 0 to 6 of the planet. The whole planet is covered, every cell that holds anything (decided 2026-11-05). Cell zoom, top zoom and the sizes they give are spike S1. | A fixed grid needs no gazetteer and no list of regions: a coordinate names its cell. A cell is the unit a device fetches, so it is also the most the tile host can learn. |
| M3 | The archives live in one place for every project that draws a map: the public bucket of `basable-maps`, a public repository and a Basable project of its own, under `tiles/` (decided 2026-11-05). It also holds the tool that cuts and publishes them, the fonts and icons, the presets, and the crate the core uses for M5 and M7. deappje holds no tiles and publishes none. | The planet is stored once, not once per project and environment, and a second project (a site that sells coloured maps) reads the same tiles. A public bucket serves any key at `$S3_PUBLIC_URL/<key>`; the platform prunes only `site/<commit>/` and sets no expiry (read in the platform's source, 2026-11-05). Its CORS admits only its own environment's hostnames, so a browser of another project is refused today: P2 below. |
| M4 | A phone keeps the cells of its groups' venues on the device and draws from them; the browser reads the same archives by range request. | On a phone the host learns a cell (S1 decides how large; on the order of 100 km) and the map works offline, like the rest of the app. A browser is often a session-only device with nowhere to keep hundreds of megabytes, so it reads live and its host learns tiles (decided 2026-11-05). |
| M5 | One tile lookup, in the core: `mapTile(z, x, y)` answers the bytes of a tile from `world` or from the cell that holds it, through a byte-range seam the shell provides (a file on a phone, a range request in the browser). The shell gives MapLibre one source and answers its tile requests from the core. | The core owns what must behave the same on every device. It also keeps the three shells off MapLibre's own archive handling, which differs between the web and the native engines. Spike S3; the fallback is MapLibre reading the archives itself, one source per cell. |
| M6 | MapLibre draws: MapLibre GL JS in the browser, MapLibre Native on the phones. Fonts and icons are the project's own copies, in the web bundle and in the apps. | The one renderer with the same style document on all three. A style that names a font host would send that host every area viewed. |
| M7 | The look is data, and the user's. A look is a preset plus colours (land, water, green, roads, buildings, labels, borders), the border width, a switch per border level (country, region, county, locality) and labels on or off. The core turns a look into the style document (`mapStyle(look)`); the shell hands it to MapLibre. Kept on the device, a look per device (decided 2026-11-05); a look a group shares is later. | Vector tiles are drawn on the device, so a look costs no tiles and no server. One implementation of the style keeps the map the same on every device with the same look. |
| M8 | A venue's place is a pin the user sets (a long press on the map), the device's own position, or typed coordinates. No address search. | A geocoder is a server that reads the query, and the platforms' own geocoders send it to Apple or Google. |

## What sits where

```
<maps>/tiles/current.json                     { "build": "<build>" }
<maps>/tiles/<build>/manifest.json            cell zoom, zoom range, attribution,
                                              world and every cell: size, sha256
<maps>/tiles/<build>/world.pmtiles            zooms 0 to 6, the planet
<maps>/tiles/<build>/cells/<x>/<y>.pmtiles    one cell, zooms 7 to 14
```

`<maps>` is the public address of `basable-maps`' bucket and `<build>` the planet build's
date. A device reads `current.json`, then that build's manifest; a cell the manifest does
not list holds nothing (open sea), and the map there is the `world` archive's. The
address is one value, the same for preview and live, handed to the core at construction.

| Who | Holds and does |
|---|---|
| `basable-maps` (its own repository, public) | the bucket with `tiles/`; the tool that, given a planet build, cuts `world` and every cell, hashes them, writes the manifest, uploads, and moves `current.json` last (in Rust on the `pmtiles` crate if its writer is up to it, S4, around Protomaps' `pmtiles extract` otherwise), run inside the project, where its bucket key is; the fonts as glyph ranges and the icons as a sprite; the presets; and a crate: the cell arithmetic, the manifest, the tile lookup over a byte-range trait, a look turned into a style. |
| The core (this repository) | depends on that crate and exports it to the shells: `mapCells(group)` and the cell under a coordinate, a fetched cell checked against the manifest's hash, `mapTile`, `mapStyle`; keeps the look and which cells are on the device. |
| A shell (this repository) | shows MapLibre with the core's style and answers its tile requests from the core (a protocol handler in the browser, the HTTP client's interceptor on Android, a URL protocol on iOS); fetches the cells the core names with the platform's downloader, on wifi unless the user says otherwise, with their size shown first; the pins, the long press, the device's position, the look editor. The fonts and icons are vendored from `basable-maps` into the web bundle and the apps at build. |
| deappje's server | no tiles and no map traffic; one field, `quiet`, on the relay's push ("Live location", L6). |

A device drops a cell no venue of its groups needs after 30 days unused. A new build is
taken cell by cell, when the map next wants the cell and the network allows; the old
cell serves until then.

## No tile server, here or there

Changing the colours, the border width or which borders show needs no server: the tiles
are data and the device draws them from the style. A tile server such as Martin (Rust,
from the MapLibre project) serves tiles, fonts, icons and style files, all of which a
bucket serves as files, and it can render a style into pictures on the server. That last
part is for a product that sells a picture of a map; a look applied that way would tell
the server both the look and the area, tile by tile.

So deappje runs none, and its server never sees map traffic. If one is ever run it is in
`basable-maps`, once, for one of two reasons: P2 answered by an endpoint, or rendered
pictures.

## What the look can change

Everything the tiles carry and nothing they do not. The Protomaps schema has a
`boundaries` layer whose lines say their level (`kind`: country, region, county,
locality; `kind_detail`: the administrative level), so a border level is switched off by
hiding its layer or filtering it out, and its thickness is its line width. Colours are
paint properties per layer. The presets are the project's (a light and a dark one and a
few coloured ones); a user's look is a preset with their changes on top.

The map says "© OpenStreetMap" in a corner on every shell: the tiles are a produced work
of the OpenStreetMap database under the ODbL. The Protomaps design is CC0 and its code
BSD-3; the project's presets are its own.

## Live location

Round 26 (2026-11-06). The Map shows the group's recommendations and, for as long as each
chooses, where its members are.

| # | Decision | Rationale |
|---|---|---|
| L1 | A position is an object like any other: type 81, `location`, one per member per group (id = UUIDv5(group_id, "location/" + user_id)), holding `geo`, `accuracy_m`, `recorded_at` and `until`. Only its member's devices write it. | The log already carries encrypted values to exactly the group's devices; a position needs nothing more. The server sees that something was written, never a place. |
| L2 | Sharing is for a set time: the person picks 15 minutes, an hour or 8 hours, and `until` says when it ends. There is no sharing without an end. | A position nobody remembered to stop is how this feature fails everywhere else. |
| L3 | While sharing, the phone writes at most once a minute, and only when it has moved at least 50 metres from the position it last wrote. A phone that stands still writes nothing. | The user's rule (2026-11-06). A still phone costs no data, no writes and almost no battery. |
| L4 | That rule is the core's: the shell hands every fix to `locationFix`, and the core decides whether it is written. | One implementation of "a minute and 50 metres" on both phones. |
| L5 | It ends by a tombstone: the sharer's phone deletes the object at `until` or when its person stops. No device shows a position past its `until`, and a device that syncs and finds one more than an hour past it deletes it, the first to notice, as with old messages. | A phone that died mid-share must not leave its last position in every device's store. |
| L6 | A position write wakes nobody: its push is marked `quiet`, and the relay advances the head without `GroupHeadAdvanced` (`02-relay.md`, "Push"). A device gets positions when it syncs: on the timer while the app is open, and when the Map is opened. | A write a minute would otherwise be a silent push a minute to every member's phone, which the phones' systems throttle and their batteries pay for. The one change on the server in this file. |
| L7 | A position is never in the timeline, the unread counts or the export. | It is where someone is now, not something the group made. |
| L8 | Phones share; the browser shows. | A tab does not run in the background. |
| L9 | The phone's own positioning: `CLLocationManager` on iOS with background updates while sharing, the platform's `LocationManager` on Android in a foreground service with its notice. Not Google's fused provider. | The fused provider sends what the phone hears (networks, cells) to Google. iOS's positioning is the system's and cannot be chosen. |

The core: `shareLocation(group, until)`, `stopSharing(group)`, `locationFix(lat, lng,
accuracy, at)`, `sharing()` (in which groups, until when) and `liveLocations(group)`, the
positions to show now with whose they are, how old and until when. The shell: the
permission, the fixes (in the background while sharing), the notice on every screen that
sharing is on and until when, with a way to stop it, and the pins.

**Built in the core (2026-12-24), with the relay's `quiet`; F98 passes.** All five calls
exist, exported through UniFFI to both phones; the browser has `liveLocations` only (L8).
What they do beyond the decisions above:

- `shareLocation` refuses an end that is not ahead or is more than 8 hours away (`Invalid`), a
  viewer (`Forbidden`) and a group the device holds no key of (`NoKey`). It writes nothing;
  the first fix does. Called again while sharing it moves the end, and a position already
  written takes the new end at once, since a still phone would otherwise never say it.
- `locationFix` answers which groups it wrote to (sync to send it) and which shares it
  ended (a fix at or after `until`); the minute is between the fixes' own times. A member
  made a viewer while sharing stops sharing there.
- `sharing()` is this device's own (kept on the device, never synced): another phone of the
  same person neither shows the notice nor writes. A sync after `until` ends the share and
  says so in `SyncReport.sharing_ended`.
- `liveLocations` answers the caller's own position too (`mine`), and only a position under
  the id of the member who wrote it. Deleting one's own position with `deleteObject` stops
  sharing; another member's, or editing any, is `Forbidden`.
- The open call below takes its default: a still phone writes nothing, and there is no
  heartbeat.
- Not yet: the section's name in `GroupSection` comes with the map, so no shell shows a
  section it cannot draw.

What the server learns: that a device writes about once a minute for a while, so that
somebody shares, and for how long. Not who looks, and never where.

**Open call: a still phone and a dead one look the same.** Both stop writing. The default
is the rule as given: nothing is written without movement, and the screen says when the
position was taken. The alternative is one write every 15 minutes while still, so a
missing one means the phone is gone.

## Spikes, before any of it is built

| # | Question | How |
|---|---|---|
| S1 | Which cell zoom (7, 8 or 9) and top zoom (14 or 15) keep a dense city's cell near 100 MB, and what a first coverage weighs in the bucket | `pmtiles extract --dry-run` over a few cells of a current build; the platform's storage price |
| S2 | MapLibre under Bazel on the three: the npm package, the Android SDK from Maven, the iOS framework as an imported XCFramework | a map of `world` on each shell, behind `--//:apps` on the phones |
| S3 | A tile request answered by the app on each engine: `addProtocol` in the browser, the HTTP client's interceptor on Android, a `URLProtocol` on iOS | the same map with its one source served from a local archive through the core |
| S4 | The `pmtiles` crate: its reader over a byte-range trait of our own, compiled for wasm too; its writer for the tool | a core test reading a fixture archive through a memory seam; the tool cutting one cell |
| S5 | Fonts and icons with no network: glyph ranges and a sprite in the web bundle, and on a phone copied to disk at first run (the native engines want file paths) | labels and icons drawn in airplane mode |
| S6 | Range reads from deappje's web origin against `basable-maps`' bucket, once P2 admits it | the browser map on preview; the bucket's CORS exposes only `ETag`, which is what the reader needs |

A spike that answers no changes the decision it tests in this file before code follows.

## Before step 4: what must exist

| # | What | State |
|---|---|---|
| P1 | `basable-maps`: the repository, its Basable project with object storage, the tool and a first planet build published, the fonts, icons and presets, the crate released | not started; planned in the platform's repository, `docs/todo/basable-maps-plan.md` (2026-11-06) |
| P2 | A browser of another project may read `basable-maps`' bucket. The phones never needed anything for it. | built in the platform on 2026-11-06, not deployed yet: every public bucket answers a page on any origin for reads, with no setting (the platform's bucket rule had admitted only the bucket's own environment). |

## Order

After the shells' second pass (`07-shells.md`, "Order") and once P1 and P2 hold: the
spikes that are deappje's (S2, S3, S5, S6; S1 and S4 are `basable-maps`'); then the relay's
`quiet` and the core (the crate behind `mapCells`, `mapTile` and `mapStyle`, type 81 and
the location calls, the section's name in `GroupSection`; F90 to F93 and F98); then each
shell (F94 to F97 and F99). The relay's `quiet`, type 81, the location calls and F98 went
first, on 2026-12-24, since they need no tiles; the rest waits as above.

## Decided on 2026-11-05

1. The browser reads tiles live, by range request.
2. A look is per device.
3. The whole planet is covered.
4. The tiles, the tool, the fonts and the shared code live in `basable-maps`, a public
   repository of its own, not in each project that draws a map.

And on 2026-11-06 (round 26): the section is the Map, with the recommendations and live
positions; a position is an object of its own that a phone writes for a set time, at most
once a minute and only after moving.

## Later

Search inside the cells a device holds (the tiles carry place and venue names, so it
needs no server); a styled map as a picture to share or print.

## Checked on 2026-11-05

Protomaps builds, `pmtiles extract`, `--maxzoom`, `--dry-run` and the planet's size:
docs.protomaps.com (getting started, basemap downloads). The schema's `boundaries` layer
and the licences: docs.protomaps.com (basemap layers) and the basemaps repository.
MapLibre Native reads PMTiles from Android 11.8.0 and iOS 6.10.0 (MapLibre newsletter,
January 2025); whether it reads a local file by URL was not confirmed, which is one
reason for M5. Martin and the `pmtiles` crate: their repositories. Not confirmed: the
browser reader's local-file source, and every size above, which S1 measures.
