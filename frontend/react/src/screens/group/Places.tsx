import { type FormEvent, useState } from "react";
import { body, type Fields, type Typed, type VenueCategory } from "../../core/objects";
import type { SectionProps } from "./data";
import { Byline, Comments, Reactions } from "./parts";

/** The categories in the order the list shows them. */
const CATEGORIES: { category: VenueCategory; title: string; one: string }[] = [
  { category: "Bar", title: "Bars", one: "Bar" },
  { category: "Pub", title: "Pubs", one: "Pub" },
  { category: "Club", title: "Clubs", one: "Club" },
  { category: "Restaurant", title: "Restaurants", one: "Restaurant" },
  { category: "Other", title: "Other places", one: "Other" },
];

/** A venue's link as something to follow: a web address only, never a script. */
function webLink(url: string): string | undefined {
  try {
    const parsed = new URL(url);
    return parsed.protocol === "https:" || parsed.protocol === "http:" ? parsed.href : undefined;
  } catch {
    return undefined;
  }
}

/**
 * A group's Map section, as far as it goes without a map: the group's
 * recommendations, its venues by category, each with its comments and
 * reactions. No shell embeds a map of a third party, since whoever serves
 * the tiles sees where a device looks (docs/01-deappje/07-shells.md); the
 * map comes on tiles the project serves itself (08-map.md). A venue's
 * position is kept as it was written, for that map.
 */
export function Places(ctx: SectionProps) {
  const { client, groupId, data, write, reads } = ctx;
  const venues = data.all("Venue").sort((a, b) => a.body.fields.name.localeCompare(b.body.fields.name));
  const [editing, setEditing] = useState<string | undefined>();
  const edited = data.one(editing, "Venue");

  return (
    <>
      <p className="notice">The map itself comes later, on tiles of the project's own. Until then, the list.</p>
      <h3>Recommendations</h3>
      {venues.length === 0 ? (
        <p className="notice">No recommendations yet.</p>
      ) : (
        CATEGORIES.filter(({ category }) => venues.some((v) => v.body.fields.category === category)).map(({ category, title }) => (
          <section key={category} className="day" aria-labelledby={`places-${category}`}>
            <h4 id={`places-${category}`}>{title}</h4>
            <ul className="posts">
              {venues
                .filter((v) => v.body.fields.category === category)
                .map((v) => {
                  const f = v.body.fields;
                  const link = webLink(f.url);
                  return (
                    <li key={v.id} className={v.pending ? "pending" : ""}>
                      <article aria-label={f.name}>
                        <p className="text">
                          <strong>{f.name}</strong>
                        </p>
                        {f.address && <p className="text">{f.address}</p>}
                        {f.geo && (
                          <p className="meta">
                            {f.geo.lat}, {f.geo.lng}
                          </p>
                        )}
                        {f.url && (
                          <p className="text">
                            {link ? (
                              <a href={link} target="_blank" rel="noopener noreferrer">
                                {f.url}
                              </a>
                            ) : (
                              f.url
                            )}
                          </p>
                        )}
                        {f.notes && <p className="text">{f.notes}</p>}
                        <Byline of={v} data={data}>
                          {!reads && (
                            <>
                              {" · "}
                              <button type="button" className="link" onClick={() => setEditing(v.id)} aria-label={`Edit ${f.name}`} disabled={write.busy}>
                                Edit
                              </button>
                              {" · "}
                              <button type="button" className="link" onClick={() => void write.run(() => client.core.deleteObject(groupId, v.id))} aria-label={`Delete ${f.name}`} disabled={write.busy}>
                                Delete
                              </button>
                            </>
                          )}
                        </Byline>
                        <Reactions of={v.id} ctx={ctx} />
                        <Comments of={v.id} ctx={ctx} />
                      </article>
                    </li>
                  );
                })}
            </ul>
          </section>
        ))
      )}
      {/* Keyed by what it edits: another place, or none, is another form. */}
      {!reads && <VenueForm key={edited?.id ?? "new"} ctx={ctx} venue={edited} onDone={() => setEditing(undefined)} />}
    </>
  );
}

function VenueForm({ ctx, venue, onDone }: { ctx: SectionProps; venue: Typed<"Venue"> | undefined; onDone: () => void }) {
  const { client, groupId, write } = ctx;
  const was = venue?.body.fields;
  const [name, setName] = useState(was?.name ?? "");
  const [category, setCategory] = useState<VenueCategory>(was?.category ?? "Bar");
  const [address, setAddress] = useState(was?.address ?? "");
  const [url, setUrl] = useState(was?.url ?? "");
  const [notes, setNotes] = useState(was?.notes ?? "");
  // Where it is, as two numbers: there is no map to pick it on yet.
  const [lat, setLat] = useState(was?.geo ? String(was.geo.lat) : "");
  const [lng, setLng] = useState(was?.geo ? String(was.geo.lng) : "");
  const [problem, setProblem] = useState<string | undefined>();

  const submit = async (e: FormEvent) => {
    e.preventDefault();
    if (!name.trim()) return setProblem("The place needs a name.");
    const typed = [lat, lng].map((v) => v.trim().replace(",", "."));
    if ((typed[0] === "") !== (typed[1] === "")) return setProblem("A position is a latitude and a longitude: give both, or neither.");
    const geo = typed[0] === "" ? undefined : { lat: Number(typed[0]), lng: Number(typed[1]) };
    if (geo && (!Number.isFinite(geo.lat) || !Number.isFinite(geo.lng))) return setProblem("A latitude and a longitude are numbers, like 52.3623 and 4.8838.");
    setProblem(undefined);
    const fields: Fields["Venue"] = { name: name.trim(), category, address: address.trim(), geo, url: url.trim(), notes: notes.trim() };
    const value = body("Venue", fields);
    const saved = await write.run(() => (venue ? client.core.editObject(groupId, venue.id, value) : client.core.createObject(groupId, undefined, value)));
    if (!saved) return;
    if (venue) {
      onDone();
    } else {
      setName("");
      setLat("");
      setLng("");
      setAddress("");
      setUrl("");
      setNotes("");
    }
  };

  const title = venue ? `Edit ${was?.name}` : "A new place";
  return (
    <form className="fields" onSubmit={submit} aria-label={title}>
      <h3>{title}</h3>
      <label>
        Name
        <input value={name} onChange={(e) => setName(e.target.value)} disabled={write.busy} />
      </label>
      <label>
        Category
        <select value={category} onChange={(e) => setCategory(e.target.value as VenueCategory)} disabled={write.busy}>
          {CATEGORIES.map((c) => (
            <option key={c.category} value={c.category}>
              {c.one}
            </option>
          ))}
        </select>
      </label>
      <label>
        Address
        <input value={address} onChange={(e) => setAddress(e.target.value)} disabled={write.busy} />
      </label>
      <label>
        Latitude
        <input value={lat} onChange={(e) => setLat(e.target.value)} inputMode="decimal" placeholder="52.3623" disabled={write.busy} />
      </label>
      <label>
        Longitude
        <input value={lng} onChange={(e) => setLng(e.target.value)} inputMode="decimal" placeholder="4.8838" disabled={write.busy} />
      </label>
      <label>
        Link
        <input value={url} onChange={(e) => setUrl(e.target.value)} inputMode="url" disabled={write.busy} />
      </label>
      <label>
        Notes
        <textarea value={notes} onChange={(e) => setNotes(e.target.value)} rows={2} disabled={write.busy} />
      </label>
      {problem && (
        <p className="notice-error" role="alert">
          {problem}
        </p>
      )}
      <span className="actions">
        <button type="submit" disabled={write.busy}>
          {venue ? "Save the place" : "Add the place"}
        </button>
        {venue && (
          <button type="button" onClick={onDone}>
            Cancel
          </button>
        )}
      </span>
    </form>
  );
}
