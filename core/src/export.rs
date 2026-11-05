//! The export: everything the device holds of a group, or of every group,
//! as one file a person can read without the app (the scope ledger's
//! "Data export": client-side, and the only backup there is, since the
//! server keeps a group's rows four weeks). Nothing here asks the server.
//!
//! The bundle is a ZIP archive, files stored as they are ([`crate::zip`]):
//!
//! ```text
//! README.txt                  what this is and how to read it
//! index.html                  the groups in the archive, linked
//! <group>/index.html          one group, to read in any browser: members,
//!                             timeline, chat, photos, lists, notes,
//!                             calendar, polls, money, places
//! <group>/data.json           the same group, complete, for a program
//! <group>/media/<id>.<ext>    avatars and photo thumbnails, by object id
//! ```
//!
//! `<group>` is the group's name as a file name with the start of its id.
//! `data.json` is `{ "format": "deappje-export", "version": 1, ... }` with
//! every object the device could open: `id`, `type` (the plan's name,
//! `todo_item`), `parent_id`, `author`, `authored_at` and `edited_at` (ISO
//! 8601 and `_ms`), `seq`, `pending`, and `fields` as the bindings name
//! them. An image field is the path of its file under `media/`, any other
//! byte field hexadecimal; `notes` is every note's text by id. Invite
//! secrets are left out (they vouch for joiners, they are nobody's
//! content), and so are the full-size files: the device holds their
//! references, which are in `data.json`, not their bytes.
//!
//! Times are UTC, amounts minor units in `data.json` and decimal in the
//! pages; the pages are English.

use std::collections::BTreeMap;
use std::fmt::Write as _;

use uuid::Uuid;

use crate::civil::{self, Date};
use crate::facade::{ObjectBody, ObjectView};
use crate::ids;
use crate::types::*;
use crate::zip::ZipWriter;

/// The format's name and version in `data.json`.
pub const FORMAT: &str = "deappje-export";
/// The version of the bundle's layout and of `data.json`.
pub const FORMAT_VERSION: u32 = 1;

/// An export, ready for the share sheet or a download.
#[derive(Debug, Clone, PartialEq, Eq)]
#[cfg_attr(not(target_arch = "wasm32"), derive(uniffi::Record))]
pub struct ExportBundle {
    /// A name for the file, `deappje-<group>-<date>.zip`.
    pub file_name: String,
    /// `application/zip`.
    pub mime_type: String,
    /// The archive.
    pub bytes: Vec<u8>,
    /// How many groups are in it.
    pub groups: u32,
    /// How many objects are in it.
    pub objects: u32,
}

/// One group as the device holds it.
pub struct GroupData {
    /// The group.
    pub group_id: Uuid,
    /// Its parent, when the device knows it is a subgroup.
    pub parent_group_id: Option<Uuid>,
    /// Every object the device can open.
    pub objects: Vec<ObjectView>,
    /// The text of every note, by note.
    pub notes: BTreeMap<Uuid, String>,
}

/// Who exported, where and when.
pub struct Origin {
    /// When, on the device's clock.
    pub exported_at_ms: i64,
    /// The signed-in user, if known.
    pub user_id: Option<Uuid>,
    /// The device.
    pub device_id: Uuid,
    /// Its fingerprint.
    pub fingerprint: String,
}

// ---- Small things ----

fn esc(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    for c in text.chars() {
        match c {
            '&' => out.push_str("&amp;"),
            '<' => out.push_str("&lt;"),
            '>' => out.push_str("&gt;"),
            '"' => out.push_str("&quot;"),
            '\'' => out.push_str("&#39;"),
            c => out.push(c),
        }
    }
    out
}

fn hex(bytes: &[u8]) -> String {
    bytes.iter().fold(String::with_capacity(bytes.len() * 2), |mut out, b| {
        let _ = write!(out, "{b:02x}");
        out
    })
}

/// The extension of an image by its first bytes; `bin` when it is none
/// this knows.
fn image_extension(bytes: &[u8]) -> &'static str {
    match bytes {
        [0xFF, 0xD8, 0xFF, ..] => "jpg",
        [0x89, b'P', b'N', b'G', ..] => "png",
        [b'G', b'I', b'F', b'8', ..] => "gif",
        [b'R', b'I', b'F', b'F', _, _, _, _, b'W', b'E', b'B', b'P', ..] => "webp",
        [_, _, _, _, b'f', b't', b'y', b'p', b'a', b'v', b'i', b'f', ..] => "avif",
        [_, _, _, _, b'f', b't', b'y', b'p', b'h', b'e', b'i', ..] | [_, _, _, _, b'f', b't', b'y', b'p', b'm', b'i', b'f', b'1', ..] => "heic",
        _ => "bin",
    }
}

/// A name as part of a file name: lowercase letters and digits, the rest
/// one hyphen.
fn slug(name: &str) -> String {
    let mut out = String::new();
    for c in name.chars().flat_map(char::to_lowercase) {
        if c.is_ascii_alphanumeric() {
            out.push(c);
        } else if !out.is_empty() && !out.ends_with('-') {
            out.push('-');
        }
    }
    let out: String = out.trim_end_matches('-').chars().take(40).collect();
    if out.is_empty() { "group".to_owned() } else { out }
}

/// How many decimals a currency's minor unit is: 2 but for the ones ISO
/// 4217 gives none or three.
fn minor_digits(currency: &str) -> u32 {
    match currency {
        "BIF" | "CLP" | "DJF" | "GNF" | "ISK" | "JPY" | "KMF" | "KRW" | "PYG" | "RWF" | "UGX" | "UYI" | "VND" | "VUV" | "XAF" | "XOF" | "XPF" => 0,
        "BHD" | "IQD" | "JOD" | "KWD" | "LYD" | "OMR" | "TND" => 3,
        _ => 2,
    }
}

/// An amount in minor units as a person writes it: `12.34 EUR`.
pub fn money(amount: i64, currency: &str) -> String {
    let digits = minor_digits(currency);
    let unit = 10u64.pow(digits);
    let (sign, abs) = (if amount < 0 { "-" } else { "" }, amount.unsigned_abs());
    if digits == 0 { format!("{sign}{abs} {currency}") } else { format!("{sign}{}.{:0width$} {currency}", abs / unit, abs % unit, width = digits as usize) }
}

/// The day an expense or a settlement names, or the day it was written
/// down when it names none.
fn day_of(date_ms: i64, o: &ObjectView) -> String {
    Date::of_ms(if date_ms != 0 { date_ms } else { o.authored_at_ms }).iso()
}

fn short(id: Uuid) -> String {
    id.simple().to_string()[..8].to_owned()
}

// ---- One group ----

struct Page<'a> {
    group: &'a GroupData,
    by_id: BTreeMap<Uuid, &'a ObjectView>,
    children: BTreeMap<Uuid, Vec<&'a ObjectView>>,
    names: BTreeMap<Uuid, String>,
    /// The media file of an object, relative to the group's directory.
    media: BTreeMap<Uuid, String>,
    now_ms: i64,
}

impl<'a> Page<'a> {
    fn new(group: &'a GroupData, now_ms: i64) -> Page<'a> {
        let mut objects: Vec<&ObjectView> = group.objects.iter().filter(|o| !matches!(o.body, ObjectBody::InviteSecret(_))).collect();
        objects.sort_by_key(|o| (o.authored_at_ms, o.id));
        let mut children: BTreeMap<Uuid, Vec<&ObjectView>> = BTreeMap::new();
        let (mut names, mut media) = (BTreeMap::new(), BTreeMap::new());
        for o in &objects {
            if let Some(parent) = o.parent_id {
                children.entry(parent).or_default().push(o);
            }
            let image = match &o.body {
                ObjectBody::MemberProfile(p) => {
                    names.insert(o.author, p.display_name.clone());
                    &p.avatar
                }
                ObjectBody::GroupProfile(p) => &p.avatar,
                ObjectBody::Photo(p) => &p.thumbnail,
                _ => continue,
            };
            if !image.is_empty() {
                media.insert(o.id, format!("media/{}.{}", o.id, image_extension(image)));
            }
        }
        Page { group, by_id: objects.iter().map(|o| (o.id, *o)).collect(), children, names, media, now_ms }
    }

    /// The objects in the order they were made.
    fn objects(&self) -> Vec<&'a ObjectView> {
        let mut objects: Vec<&ObjectView> = self.by_id.values().copied().collect();
        objects.sort_by_key(|o| (o.authored_at_ms, o.id));
        objects
    }

    fn roots(&self) -> impl Iterator<Item = &'a ObjectView> {
        self.objects().into_iter().filter(|o| o.parent_id.is_none())
    }

    fn children(&self, id: Uuid) -> &[&'a ObjectView] {
        self.children.get(&id).map_or(&[], Vec::as_slice)
    }

    fn profile(&self) -> Option<&'a GroupProfile> {
        match &self.by_id.get(&ids::group_profile(self.group.group_id))?.body {
            ObjectBody::GroupProfile(p) => Some(p),
            _ => None,
        }
    }

    fn name(&self) -> String {
        self.profile().map(|p| p.name.clone()).filter(|n| !n.trim().is_empty()).unwrap_or_else(|| format!("Group {}", short(self.group.group_id)))
    }

    fn directory(&self) -> String {
        format!("{}-{}", slug(&self.name()), short(self.group.group_id))
    }

    fn who(&self, user: Uuid) -> String {
        esc(&self.names.get(&user).cloned().unwrap_or_else(|| format!("member {}", short(user))))
    }

    fn image(&self, id: Uuid, class: &str) -> String {
        self.media.get(&id).map(|path| format!(r#"<img class="{class}" src="{}" alt="">"#, esc(path))).unwrap_or_default()
    }

    fn byline(&self, o: &ObjectView) -> String {
        let edited = if o.edited_at_ms > o.authored_at_ms { format!(", edited {}", civil::stamp(o.edited_at_ms)) } else { String::new() };
        format!(r#"<p class="by"><b>{}</b> · {}{edited}</p>"#, self.who(o.author), civil::stamp(o.authored_at_ms))
    }

    /// The photos, reactions and comments under an object.
    fn under(&self, id: Uuid, out: &mut String) {
        let children = self.children(id);
        let photos: Vec<&&ObjectView> = children.iter().filter(|c| matches!(c.body, ObjectBody::Photo(_))).collect();
        if !photos.is_empty() {
            out.push_str(r#"<div class="photos">"#);
            for p in photos {
                self.photo(p, out);
            }
            out.push_str("</div>");
        }
        let reactions = crate::timeline::reactions_on(&self.group.objects, id, None);
        if !reactions.is_empty() {
            let _ = write!(out, r#"<p class="reactions">{}</p>"#, reactions.iter().map(|r| format!("{} {}", esc(&r.emoji), r.count)).collect::<Vec<_>>().join(" · "));
        }
        for c in children {
            if let ObjectBody::Comment(comment) = &c.body {
                let _ = write!(out, r#"<div class="comment"><p><b>{}</b> · {}</p><p class="text">{}</p>"#, self.who(c.author), civil::stamp(c.authored_at_ms), esc(&comment.text));
                self.under(c.id, out);
                out.push_str("</div>");
            }
        }
    }

    fn photo(&self, o: &ObjectView, out: &mut String) {
        let ObjectBody::Photo(photo) = &o.body else { return };
        let _ = write!(out, r#"<figure>{}<figcaption>{}{} · {}</figcaption>"#, self.image(o.id, "thumb"), if photo.caption.is_empty() { String::new() } else { format!("{} · ", esc(&photo.caption)) }, self.who(o.author), civil::stamp(photo.taken_at.unwrap_or(o.authored_at_ms)));
        self.under(o.id, out);
        out.push_str("</figure>");
    }

    fn section(out: &mut String, title: &str, body: String) {
        if !body.is_empty() {
            let _ = write!(out, "<section><h2>{title}</h2>{body}</section>");
        }
    }

    fn members(&self) -> String {
        let mut out = String::new();
        for o in self.roots() {
            if let ObjectBody::MemberProfile(p) = &o.body {
                let birthday = p.birthday.as_ref().map(|b| format!(" · birthday {:02}-{:02}{}", b.month, b.day, b.year.map(|y| format!(" ({y})")).unwrap_or_default())).unwrap_or_default();
                let _ = write!(out, r#"<p class="member">{}<b>{}</b>{birthday}</p>"#, self.image(o.id, "avatar"), esc(&p.display_name));
            }
        }
        out
    }

    fn timeline(&self) -> String {
        let mut out = String::new();
        for o in self.roots() {
            if let ObjectBody::Post(post) = &o.body {
                let _ = write!(out, r#"<article>{}<p class="text">{}</p>"#, self.byline(o), esc(&post.text));
                self.under(o.id, &mut out);
                out.push_str("</article>");
            }
        }
        out
    }

    fn message(&self, o: &ObjectView, out: &mut String) {
        let ObjectBody::Message(message) = &o.body else { return };
        let quoted = message.reply_to.and_then(|id| self.by_id.get(&id)).map(|q| format!(r#"<p class="quote">{}: {}</p>"#, self.who(q.author), esc(&crate::timeline::title_of(&q.body)))).unwrap_or_default();
        let _ = write!(out, r#"<div class="message">{}{quoted}<p class="text">{}</p>"#, self.byline(o), esc(&message.text));
        self.under(o.id, out);
        for reply in self.children(o.id) {
            self.message(reply, out);
        }
        out.push_str("</div>");
    }

    fn chat(&self) -> String {
        let mut out = String::new();
        for o in self.roots() {
            self.message(o, &mut out);
        }
        out
    }

    fn albums(&self) -> String {
        let mut out = String::new();
        for o in self.roots() {
            if let ObjectBody::Album(album) = &o.body {
                let _ = write!(out, "<h3>{}</h3>", esc(&album.title));
                self.under(o.id, &mut out);
            }
        }
        out
    }

    fn lists(&self) -> String {
        let mut out = String::new();
        for o in self.roots() {
            let ObjectBody::TodoList(list) = &o.body else { continue };
            let _ = write!(out, "<h3>{}</h3><ul class=\"todo\">", esc(&list.title));
            let mut items: Vec<(&ObjectView, &TodoItem)> = self.children(o.id).iter().filter_map(|c| if let ObjectBody::TodoItem(i) = &c.body { Some((*c, i)) } else { None }).collect();
            items.sort_by(|a, b| a.1.pos.total_cmp(&b.1.pos).then_with(|| a.0.id.cmp(&b.0.id)));
            for (_, item) in items {
                let assignee = item.assignee.map(|u| format!(" · {}", self.who(u))).unwrap_or_default();
                let due = item.due.map(|d| format!(" · due {}", civil::stamp(d))).unwrap_or_default();
                let _ = write!(out, "<li>{} {}{assignee}{due}</li>", if item.done { "☑" } else { "☐" }, esc(&item.text));
            }
            out.push_str("</ul>");
        }
        out
    }

    fn notes(&self) -> String {
        let mut out = String::new();
        for o in self.roots() {
            if let ObjectBody::Note(note) = &o.body {
                let text = self.group.notes.get(&o.id).map(String::as_str).unwrap_or("");
                let _ = write!(out, "<h3>{}</h3>{}<pre>{}</pre>", esc(&note.title), self.byline(o), esc(text));
            }
        }
        out
    }

    fn calendar(&self) -> String {
        let mut events: Vec<(&ObjectView, &Event)> = self.roots().filter_map(|o| if let ObjectBody::Event(e) = &o.body { Some((o, e)) } else { None }).collect();
        events.sort_by_key(|(o, e)| (e.starts, o.id));
        let mut out = String::new();
        for (o, event) in events {
            let when = if event.all_day {
                let (first, last) = (Date::of_ms(event.starts).iso(), Date::of_ms(event.ends.max(event.starts)).iso());
                if first == last { first } else { format!("{first} to {last}") }
            } else {
                format!("{} to {}", civil::stamp(event.starts), civil::stamp(event.ends))
            };
            let yearly = if event.yearly { " · every year" } else { "" };
            let place = if event.location.is_empty() { String::new() } else { format!(" · {}", esc(&event.location)) };
            let _ = write!(out, "<p><b>{}</b> · {when}{yearly}{place}</p>", esc(&event.title));
            self.under(o.id, &mut out);
        }
        out
    }

    fn polls(&self) -> String {
        let mut out = String::new();
        for o in self.roots() {
            let ObjectBody::Poll(poll) = &o.body else { continue };
            let Some(tally) = crate::polls::tally(&self.group.objects, o.id, None, self.now_ms) else { continue };
            let _ = write!(out, "<h3>{}</h3>{}<ul>", esc(&poll.question), self.byline(o));
            for option in &tally.options {
                let label = match option.slot {
                    Some(slot) if poll.kind == PollKind::Dates => civil::stamp(slot),
                    _ => esc(&option.text),
                };
                let names = |users: &[Uuid]| users.iter().map(|u| self.who(*u)).collect::<Vec<_>>().join(", ");
                let maybe = if option.maybe > 0 { format!(" · maybe {} ({})", option.maybe, names(&option.maybe_voters)) } else { String::new() };
                let yes = if option.yes > 0 { format!(" ({})", names(&option.yes_voters)) } else { String::new() };
                let _ = write!(out, "<li>{label}: yes {}{yes}{maybe}</li>", option.yes);
            }
            let _ = write!(out, "</ul><p class=\"by\">{} voted</p>", tally.voters);
            self.under(o.id, &mut out);
        }
        out
    }

    fn money(&self) -> String {
        let mut out = String::new();
        for pool in crate::money::all_pool_balances(self.group.group_id, &self.group.objects) {
            let _ = write!(out, "<h3>{}{}</h3>", esc(if pool.title.is_empty() { "Pool" } else { &pool.title }), if pool.archived { " (archived)" } else { "" });
            let rows = self.children(pool.pool_id);
            let expenses: Vec<(&ObjectView, &Expense)> = rows.iter().filter_map(|c| if let ObjectBody::Expense(e) = &c.body { Some((*c, e)) } else { None }).collect();
            if !expenses.is_empty() {
                out.push_str("<table><tr><th>Date</th><th>What</th><th>Amount</th><th>Paid by</th><th>Split</th></tr>");
                for (o, e) in expenses {
                    let shares = crate::money::shares(e).map(|shares| shares.iter().map(|s| format!("{} {}", self.who(s.user_id), money(s.amount, &e.currency))).collect::<Vec<_>>().join(", ")).unwrap_or_else(|| "not counted: its shares do not add up".to_owned());
                    let tickets: Vec<String> = self.children(o.id).iter().filter_map(|c| if let ObjectBody::TicketShare(t) = &c.body { Some(format!("{} ({})", t.holder_user_id.map(|u| self.who(u)).unwrap_or_else(|| esc(&t.holder_name)), format!("{:?}", t.status).to_lowercase())) } else { None }).collect();
                    let tickets = if tickets.is_empty() { String::new() } else { format!("<br>tickets: {}", tickets.join(", ")) };
                    let _ = write!(out, "<tr><td>{}</td><td>{}{}</td><td>{}</td><td>{}</td><td>{shares}{tickets}</td></tr>", day_of(e.date, o), esc(&e.description), if e.kind == ExpenseKind::Ticket { " (tickets)" } else { "" }, money(e.amount, &e.currency), self.who(e.paid_by));
                }
                out.push_str("</table>");
            }
            for c in rows {
                if let ObjectBody::Settlement(s) = &c.body {
                    let _ = write!(out, "<p>{}: {} paid {} {}</p>", day_of(s.date, c), self.who(s.from), self.who(s.to), money(s.amount, &s.currency));
                }
            }
            for currency in &pool.currencies {
                let _ = write!(out, "<p><b>Balances</b> ({}, {} spent): ", esc(&currency.currency), money(currency.total, &currency.currency));
                out.push_str(&currency.balances.iter().map(|b| format!("{} {}", self.who(b.user_id), money(b.net, &currency.currency))).collect::<Vec<_>>().join(" · "));
                out.push_str("</p>");
                for t in &currency.settle_up {
                    let _ = write!(out, "<p>To settle: {} pays {} {}</p>", self.who(t.from), self.who(t.to), money(t.amount, &currency.currency));
                }
            }
        }
        out
    }

    fn places(&self) -> String {
        let mut out = String::new();
        for o in self.roots() {
            let ObjectBody::Venue(venue) = &o.body else { continue };
            let _ = write!(out, "<h3>{} <small>{}</small></h3>", esc(&venue.name), format!("{:?}", venue.category).to_lowercase());
            for line in [&venue.address, &venue.notes] {
                if !line.is_empty() {
                    let _ = write!(out, "<p class=\"text\">{}</p>", esc(line));
                }
            }
            if venue.url.starts_with("https://") || venue.url.starts_with("http://") {
                let _ = write!(out, r#"<p><a href="{0}">{0}</a></p>"#, esc(&venue.url));
            }
            self.under(o.id, &mut out);
        }
        out
    }

    fn html(&self, origin: &Origin) -> String {
        let name = esc(&self.name());
        let mut out = format!(r#"<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><title>{name}</title><style>{STYLE}</style></head><body><header>{}<h1>{name}</h1>"#, self.image(ids::group_profile(self.group.group_id), "avatar"));
        if let Some(profile) = self.profile().filter(|p| !p.description.is_empty()) {
            let _ = write!(out, "<p class=\"text\">{}</p>", esc(&profile.description));
        }
        let _ = write!(out, r#"<p class="by">Exported {} from device {}. Times are UTC. <a href="data.json">data.json</a> beside this page holds every object. <a href="../index.html">All groups</a></p></header>"#, civil::stamp(origin.exported_at_ms), esc(&origin.fingerprint));
        Page::section(&mut out, "Members", self.members());
        Page::section(&mut out, "Timeline", self.timeline());
        Page::section(&mut out, "Chat", self.chat());
        Page::section(&mut out, "Photos", self.albums());
        Page::section(&mut out, "Lists", self.lists());
        Page::section(&mut out, "Notes", self.notes());
        Page::section(&mut out, "Calendar", self.calendar());
        Page::section(&mut out, "Polls", self.polls());
        Page::section(&mut out, "Money", self.money());
        Page::section(&mut out, "Places", self.places());
        out.push_str("</body></html>\n");
        out
    }

    // ---- data.json ----

    /// A body's fields for `data.json`: an image is the path of its file,
    /// any other byte field hexadecimal.
    fn fields(&self, o: &ObjectView) -> serde_json::Value {
        fn walk(value: &mut serde_json::Value, image: Option<&String>) {
            match value {
                serde_json::Value::Object(map) => {
                    for (key, v) in map.iter_mut() {
                        let bytes = match (key.as_str(), &*v) {
                            ("avatar" | "thumbnail" | "sha256" | "content_key" | "secret" | "update", serde_json::Value::Array(items)) => items.iter().map(|b| b.as_u64().and_then(|b| u8::try_from(b).ok())).collect::<Option<Vec<u8>>>(),
                            _ => None,
                        };
                        match (key.as_str(), bytes) {
                            ("avatar" | "thumbnail", Some(_)) => *v = image.map_or(serde_json::Value::Null, |path| serde_json::Value::String(path.clone())),
                            (_, Some(bytes)) => *v = serde_json::Value::String(hex(&bytes)),
                            _ => walk(v, image),
                        }
                    }
                }
                serde_json::Value::Array(items) => items.iter_mut().for_each(|v| walk(v, image)),
                _ => {}
            }
        }
        let mut fields = serde_json::to_value(&o.body).ok().and_then(|mut v| v.get_mut("fields").map(serde_json::Value::take)).unwrap_or(serde_json::Value::Null);
        walk(&mut fields, self.media.get(&o.id));
        fields
    }

    fn json(&self, origin: &Origin) -> String {
        let objects: Vec<serde_json::Value> = self
            .objects()
            .into_iter()
            .map(|o| {
                serde_json::json!({
                    "id": o.id,
                    "type": o.body.object_type().name(),
                    "parent_id": o.parent_id,
                    "author": o.author,
                    "authored_at": civil::iso_instant(o.authored_at_ms),
                    "authored_at_ms": o.authored_at_ms,
                    "edited_at": civil::iso_instant(o.edited_at_ms),
                    "edited_at_ms": o.edited_at_ms,
                    "seq": o.seq,
                    "pending": o.pending,
                    "fields": self.fields(o),
                })
            })
            .collect();
        let notes: BTreeMap<String, &String> = self.group.notes.iter().map(|(id, text)| (id.to_string(), text)).collect();
        let document = serde_json::json!({
            "format": FORMAT,
            "version": FORMAT_VERSION,
            "exported_at": civil::iso_instant(origin.exported_at_ms),
            "exported_at_ms": origin.exported_at_ms,
            "exported_by": origin.user_id,
            "device_id": origin.device_id,
            "group": { "id": self.group.group_id, "parent_group_id": self.group.parent_group_id, "name": self.name() },
            "objects": objects,
            "notes": notes,
        });
        let mut text = serde_json::to_string_pretty(&document).unwrap_or_default();
        text.push('\n');
        text
    }
}

const STYLE: &str = "body{font:16px/1.5 system-ui,sans-serif;max-width:46rem;margin:0 auto;padding:1rem;color:#222}h1{margin:.2em 0}h2{border-bottom:1px solid #ccc;margin-top:2em}article,.message,.comment{border-left:3px solid #ddd;padding-left:.8rem;margin:.8rem 0}.by,figcaption,small{color:#666;font-size:.85em}.text,pre{white-space:pre-wrap;overflow-wrap:anywhere}.quote{color:#666;border-left:2px solid #ccc;padding-left:.5rem}.photos{display:flex;flex-wrap:wrap;gap:.5rem}figure{margin:0;max-width:12rem}img.thumb{max-width:12rem;max-height:12rem;display:block}img.avatar{width:2.5rem;height:2.5rem;border-radius:50%;object-fit:cover;vertical-align:middle;margin-right:.5rem}table{border-collapse:collapse}td,th{border:1px solid #ccc;padding:.2rem .5rem;text-align:left;vertical-align:top}ul.todo{list-style:none;padding-left:0}";

fn readme(origin: &Origin, groups: usize, objects: usize) -> String {
    format!(
        "deappje export\n\
         ==============\n\
         \n\
         Exported {} by {} from device {} (fingerprint {}).\n\
         \n\
         This archive is a copy of what that device held: {groups} group(s), {objects} object(s).\n\
         Open index.html in any browser to read it. Nothing in it needs the app or a\n\
         network connection.\n\
         \n\
         What is where\n\
         -------------\n\
         index.html                 the groups in this archive\n\
         <group>/index.html         one group, to read: members, timeline, chat, photos,\n\
        \x20                          lists, notes, calendar, polls, money, places\n\
         <group>/data.json          the same group, complete, for a program\n\
         <group>/media/             avatars and photo thumbnails, named by object id\n\
         \n\
         data.json\n\
         ---------\n\
         \"format\": \"{FORMAT}\", \"version\": {FORMAT_VERSION}. \"objects\" lists every object with its\n\
         id, type, parent_id, author (a user id), authored_at and edited_at (also as\n\
         *_ms, milliseconds since 1970-01-01 UTC), seq (its number in the group's log)\n\
         and its fields. Amounts are in minor units (cents). An image field (avatar,\n\
         thumbnail) is the path of its file under media/; any other binary field is\n\
         hexadecimal. \"notes\" holds the text of every note by its id.\n\
         \n\
         What is not here\n\
         ----------------\n\
         Full-size photos and ticket files: the device holds references to them (they\n\
         are in data.json), not the files; the thumbnails are here. Invite secrets.\n\
         Anything the device could not decrypt. All times are UTC.\n",
        civil::stamp(origin.exported_at_ms),
        origin.user_id.map_or_else(|| "an unknown user".to_owned(), |u| format!("user {u}")),
        origin.device_id,
        origin.fingerprint,
    )
}

/// The bundle of the groups given, in the order given. `whole_device`
/// names the file for everything rather than for its one group.
pub fn bundle(groups: &[GroupData], origin: &Origin, whole_device: bool) -> ExportBundle {
    let pages: Vec<Page> = groups.iter().map(|g| Page::new(g, origin.exported_at_ms)).collect();
    let objects: usize = pages.iter().map(|p| p.by_id.len()).sum();
    let mut zip = ZipWriter::new(origin.exported_at_ms);
    zip.file("README.txt", readme(origin, pages.len(), objects).as_bytes());
    let mut index = format!(r#"<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><title>deappje export</title><style>{STYLE}</style></head><body><h1>deappje export</h1><p class="by">Exported {} from device {}. See README.txt for what is in this archive.</p><ul>"#, civil::stamp(origin.exported_at_ms), esc(&origin.fingerprint));
    for page in &pages {
        let directory = page.directory();
        let parent = page.group.parent_group_id.and_then(|p| pages.iter().find(|other| other.group.group_id == p)).map(|p| format!(" <small>in {}</small>", esc(&p.name()))).unwrap_or_default();
        let _ = write!(index, r#"<li><a href="{directory}/index.html">{}</a>{parent} <small>{} object{}</small></li>"#, esc(&page.name()), page.by_id.len(), if page.by_id.len() == 1 { "" } else { "s" });
        zip.file(&format!("{directory}/index.html"), page.html(origin).as_bytes());
        zip.file(&format!("{directory}/data.json"), page.json(origin).as_bytes());
        for (id, path) in &page.media {
            let bytes = match page.by_id.get(id).map(|o| &o.body) {
                Some(ObjectBody::MemberProfile(p)) => &p.avatar,
                Some(ObjectBody::GroupProfile(p)) => &p.avatar,
                Some(ObjectBody::Photo(p)) => &p.thumbnail,
                _ => continue,
            };
            zip.file(&format!("{directory}/{path}"), bytes);
        }
    }
    index.push_str("</ul></body></html>\n");
    zip.file("index.html", index.as_bytes());
    let what = match pages.as_slice() {
        [only] if !whole_device => slug(&only.name()),
        _ => "export".to_owned(),
    };
    ExportBundle { file_name: format!("deappje-{what}-{}.zip", Date::of_ms(origin.exported_at_ms).iso()), mime_type: "application/zip".to_owned(), bytes: zip.finish(), groups: pages.len() as u32, objects: objects as u32 }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn amounts_names_and_images_as_a_person_reads_them() {
        assert_eq!(money(1234, "EUR"), "12.34 EUR");
        assert_eq!(money(-5, "EUR"), "-0.05 EUR");
        assert_eq!(money(1500, "JPY"), "1500 JPY");
        assert_eq!(money(1234, "KWD"), "1.234 KWD");
        assert_eq!(money(0, "USD"), "0.00 USD");
        assert_eq!(slug("Zomer '26 — de Alpen!"), "zomer-26-de-alpen");
        assert_eq!(slug("…"), "group");
        assert_eq!(esc(r#"<a href="x">&'</a>"#), "&lt;a href=&quot;x&quot;&gt;&amp;&#39;&lt;/a&gt;");
        assert_eq!(hex(&[0, 0x0f, 0xff]), "000fff");
        assert_eq!(image_extension(&[0xFF, 0xD8, 0xFF, 0xE0]), "jpg");
        assert_eq!(image_extension(b"\x89PNG\r\n"), "png");
        assert_eq!(image_extension(b"RIFF\x00\x00\x00\x00WEBPVP8 "), "webp");
        assert_eq!(image_extension(b"\x00\x00\x00\x18ftypheic"), "heic");
        assert_eq!(image_extension(b"hello"), "bin");
    }
}
