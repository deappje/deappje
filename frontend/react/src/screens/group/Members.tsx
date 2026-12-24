import { type FormEvent, useEffect, useState } from "react";
import { body, type Fields, isType } from "../../core/objects";
import { thumbnail } from "../../media/image";
import { useRaster } from "../../media/platform";
import { inlineImage } from "../../media/show";
import { navigate } from "../../router";
import { useDerived } from "../use";
import type { SectionProps } from "./data";
import { answeredAt, firstEndIn, sharedUntil, takenAgo } from "./positions";

const ROLES = ["admin", "member", "viewer"] as const;
const MONTHS = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"];

/**
 * A group's members with their roles. An admin changes a role and removes
 * a member, after which the keys are rotated so what is written from then
 * on is beyond the one removed. Everyone edits their own profile, and
 * only their own, and can leave. Who shares their position now is listed
 * beside them, in words.
 */
export function Members(ctx: SectionProps) {
  const { client, groupId, userId, data, write, reads } = ctx;
  const [confirming, setConfirming] = useState<string | undefined>();
  const admin = data.group?.role === "admin";
  const members = data.members;

  const remove = (user: string) =>
    void write.run(async () => {
      setConfirming(undefined);
      await client.core.removeMember(groupId, user);
      // The next key generation, for the holders that remain.
      await client.core.rotateKeys(groupId);
    });

  const leave = async () => {
    setConfirming(undefined);
    if (await write.run(() => client.core.leaveGroup(groupId))) navigate("/", true);
  };

  return (
    <>
      {members === undefined ? (
        <p className="notice">The members are listed by the server, which could not be asked.</p>
      ) : (
        <ul className="list members" aria-label="Members">
          {members.map((m) => {
            const name = data.nameOf(m.user_id);
            const avatar = inlineImage(data.memberProfile(m.user_id)?.body.fields.avatar ?? []);
            const me = m.user_id === userId;
            return (
              <li key={m.user_id}>
                <span className="member">
                  {avatar ? <img src={avatar} alt="" className="avatar" /> : <span className="avatar" aria-hidden="true" />}
                  <span>
                    <strong>{name}</strong>
                    {me && " (you)"}
                    <br />
                    <span className="meta">
                      {m.role} · joined {new Date(m.joined_at_ms).toLocaleDateString()}
                    </span>
                  </span>
                </span>
                {admin && !me && (
                  <span className="actions">
                    <select value={m.role} onChange={(e) => void write.run(() => client.core.setMemberRole(groupId, m.user_id, e.target.value))} aria-label={`Role of ${name}`} disabled={write.busy}>
                      {ROLES.map((r) => (
                        <option key={r} value={r}>
                          {r}
                        </option>
                      ))}
                    </select>
                    {confirming === m.user_id ? (
                      <>
                        <button type="button" onClick={() => remove(m.user_id)} disabled={write.busy}>
                          Remove {name} for good
                        </button>
                        <button type="button" className="link" onClick={() => setConfirming(undefined)}>
                          Keep
                        </button>
                      </>
                    ) : (
                      <button type="button" className="link" onClick={() => setConfirming(m.user_id)} aria-label={`Remove ${name}`} disabled={write.busy}>
                        Remove
                      </button>
                    )}
                  </span>
                )}
              </li>
            );
          })}
        </ul>
      )}
      <Positions {...ctx} />
      <Devices {...ctx} />
      {data.group?.parent_group_id && !reads && <FromParent ctx={ctx} parent={data.group.parent_group_id} />}
      {/* Keyed by the profile as it stands: one that arrives from another device fills the form. */}
      {!reads && <ProfileForm key={data.memberProfile(userId)?.edited_at_ms ?? 0} {...ctx} />}
      <p className="actions">
        {confirming === "leave" ? (
          <>
            <button type="button" onClick={() => void leave()} disabled={write.busy}>
              Leave for good
            </button>
            <button type="button" className="link" onClick={() => setConfirming(undefined)}>
              Stay
            </button>
          </>
        ) : (
          <button type="button" className="link" onClick={() => setConfirming("leave")} disabled={write.busy}>
            Leave the group
          </button>
        )}
      </p>
    </>
  );
}

/** After a position's end, how long the screen waits before it asks again: the core may answer a moment before its own clock has passed it. */
const END_SLACK_MS = 250;

/**
 * Who shares their position in the group now, how long ago it was taken
 * and until when, as the core answers (`liveLocations`), asked again
 * whenever the group was read again (every sync) and when the first of
 * them ends. Never where, and no way to share: phones share, the browser
 * shows (docs/01-deappje/08-map.md, L8). The pins come with the map.
 */
function Positions({ client, groupId, data }: SectionProps) {
  const [round, setRound] = useState(0);
  const positions = useDerived(() => client.core.liveLocations(groupId), [client, groupId, data, round]);
  const shown = positions.value;
  useEffect(() => {
    const left = firstEndIn(shown ?? []);
    if (left === undefined) return;
    const timer = setTimeout(() => setRound((r) => r + 1), left + END_SLACK_MS);
    return () => clearTimeout(timer);
  }, [shown]);
  return (
    <section className="positions" aria-label="Positions">
      <h3>Sharing their position</h3>
      {positions.error && <p className="notice-error">{positions.error}</p>}
      {shown !== undefined && shown.length === 0 && <p className="meta">Nobody shares their position here now. Sharing is started on a phone, for a set time.</p>}
      {shown !== undefined && shown.length > 0 && (
        <>
          <ul className="list" aria-label="Shared positions">
            {[...shown]
              .sort((a, b) => Number(b.mine) - Number(a.mine) || data.nameOf(a.user_id).localeCompare(data.nameOf(b.user_id)))
              .map((p) => (
                <li key={p.user_id}>
                  <span>
                    <strong>{p.mine ? "You" : data.nameOf(p.user_id)}</strong>
                    {p.mine && ", from another of your devices"}
                    <br />
                    <span className="meta">
                      {takenAgo(p.age_ms)} · {sharedUntil(p.until_ms, answeredAt(p))}
                    </span>
                  </span>
                </li>
              ))}
          </ul>
          <p className="meta">A phone that stays where it is sends nothing new, so a position taken a while ago may still be where they are.</p>
        </>
      )}
    </section>
  );
}

/**
 * The devices that hold the group's keys, each with whose it is and the
 * fingerprint its own screen shows. One's own other devices can be taken
 * out: the server forgets the device, and the keys of every group it held
 * are rotated, so what is written from then on is beyond it.
 */
function Devices({ client, groupId, userId, data, write }: SectionProps) {
  const devices = useDerived(() => client.core.listDevices(groupId), [client, groupId, data]);
  const [confirming, setConfirming] = useState<string | undefined>();
  const remove = (deviceId: string) =>
    void write.run(async () => {
      setConfirming(undefined);
      // The core answers the groups whose keys the device held and this one can rotate.
      for (const group of await client.core.removeDevice(deviceId)) await client.core.rotateKeys(group);
    });
  return (
    <section aria-label="Devices">
      <h3>Devices</h3>
      {devices.error && <p className="notice">The devices are listed by the server, which could not be asked.</p>}
      <ul className="list">
        {(devices.value ?? []).map((d) => (
          <li key={d.device_id}>
            <span>
              <strong>{data.nameOf(d.user_id)}</strong>
              {d.this_device && " (this browser)"}
              <br />
              <span className="meta">
                {d.platform} · <code className="fingerprint">{d.fingerprint}</code>
              </span>
            </span>
            {d.user_id === userId && !d.this_device && (
              <span className="actions">
                {confirming === d.device_id ? (
                  <>
                    <span className="meta" role="alert">
                      It loses every group it holds and has to be approved again. The keys are rotated after it.
                    </span>
                    <button type="button" onClick={() => remove(d.device_id)} disabled={write.busy}>
                      Take it out
                    </button>
                    <button type="button" className="link" onClick={() => setConfirming(undefined)}>
                      Keep
                    </button>
                  </>
                ) : (
                  <button type="button" className="link" onClick={() => setConfirming(d.device_id)} aria-label={`Take out the ${d.platform} device ${d.fingerprint}`} disabled={write.busy}>
                    Take out
                  </button>
                )}
              </span>
            )}
          </li>
        ))}
      </ul>
    </section>
  );
}

/**
 * A subgroup takes its members from the group above it: someone who is in
 * that group is added here as a member or a viewer, without an invite.
 * Their devices that hold the parent's key get this one's by themselves.
 */
function FromParent({ ctx, parent }: { ctx: SectionProps; parent: string }) {
  const { client, groupId, data, write } = ctx;
  const [who, setWho] = useState("");
  const [role, setRole] = useState("member");
  const above = useDerived(async () => {
    const [known, profiles] = await Promise.all([client.core.knownMembers(parent), client.core.listObjectsOf(parent, ["MemberProfile"])]);
    const names = new Map(profiles.map((p) => [p.author, isType(p, "MemberProfile") ? p.body.fields.display_name : ""]));
    return known.members.map((m) => ({ id: m.user_id, name: names.get(m.user_id) || m.user_id.slice(0, 8) }));
  }, [client, parent, data]);
  const here = new Set((data.members ?? []).map((m) => m.user_id));
  const addable = (above.value ?? []).filter((m) => !here.has(m.id));

  const add = async (e: FormEvent) => {
    e.preventDefault();
    if (!who) return;
    if (await write.run(() => client.core.addMember(groupId, who, role))) setWho("");
  };

  return (
    <form className="fields" onSubmit={add} aria-label="Add someone from the group above">
      <h3>Add someone from the group above</h3>
      {above.error && <p className="notice">Its members are listed by the server, which could not be asked.</p>}
      <label>
        Who
        <select value={who} onChange={(e) => setWho(e.target.value)} disabled={write.busy}>
          <option value="">{addable.length === 0 ? "Everyone of it is here already" : "Choose…"}</option>
          {addable.map((m) => (
            <option key={m.id} value={m.id}>
              {m.name}
            </option>
          ))}
        </select>
      </label>
      <label>
        As
        <select value={role} onChange={(e) => setRole(e.target.value)} disabled={write.busy}>
          <option value="member">Member: reads and writes</option>
          <option value="viewer">Viewer: reads only</option>
        </select>
      </label>
      <span className="actions">
        <button type="submit" disabled={write.busy || !who}>
          Add to this subgroup
        </button>
      </span>
    </form>
  );
}

/** One's own profile in this group: the name the others see, a picture, a birthday. */
function ProfileForm({ client, groupId, userId, data, write }: SectionProps) {
  const raster = useRaster();
  const was = data.memberProfile(userId)?.body.fields;
  const [name, setName] = useState(was?.display_name ?? "");
  const [avatar, setAvatar] = useState<number[]>(was?.avatar ?? []);
  const [month, setMonth] = useState(was?.birthday ? String(was.birthday.month) : "");
  const [day, setDay] = useState(was?.birthday ? String(was.birthday.day) : "");
  const [year, setYear] = useState(was?.birthday?.year ? String(was.birthday.year) : "");
  const [problem, setProblem] = useState<string | undefined>();
  const [round, setRound] = useState(0);

  const pick = async (file: File | undefined) => {
    if (!file) return;
    try {
      // A picture inside the value: the thumbnail's size and budget (06-object-types.md, type 2).
      const picture = await raster.decode(file);
      try {
        setAvatar(Array.from(await thumbnail(picture)));
        setProblem(undefined);
      } finally {
        picture.close();
      }
    } catch (e) {
      setProblem(e instanceof Error ? e.message : String(e));
    }
  };

  const save = async (e: FormEvent) => {
    e.preventDefault();
    if (!name.trim()) return setProblem("The profile needs a name.");
    let birthday: Fields["MemberProfile"]["birthday"];
    if (month || day || year) {
      if (!month || !day) return setProblem("A birthday is a month and a day; the year is optional.");
      birthday = { month: Number(month), day: Number(day), year: year ? Number(year) : undefined };
    }
    setProblem(undefined);
    // One profile per member: made again, it is edited.
    if (await write.run(() => client.core.createObject(groupId, undefined, body("MemberProfile", { display_name: name.trim(), avatar, birthday })))) setRound(round + 1);
  };

  const picture = inlineImage(avatar);
  return (
    <form className="fields" onSubmit={save} aria-label="Your profile">
      <h3>Your profile in this group</h3>
      <label>
        Name
        <input value={name} onChange={(e) => setName(e.target.value)} disabled={write.busy} />
      </label>
      <span className="actions">
        {picture && <img src={picture} alt="Your picture" className="avatar" />}
        <label className="pick">
          Picture
          <input key={round} type="file" accept="image/*" onChange={(e) => void pick(e.target.files?.[0])} disabled={write.busy} />
        </label>
        {avatar.length > 0 && (
          <button type="button" className="link" onClick={() => setAvatar([])}>
            No picture
          </button>
        )}
      </span>
      <fieldset disabled={write.busy}>
        <legend>Birthday</legend>
        <span className="actions">
          <select value={month} onChange={(e) => setMonth(e.target.value)} aria-label="Month of birth">
            <option value="">Month</option>
            {MONTHS.map((m, i) => (
              <option key={m} value={i + 1}>
                {m}
              </option>
            ))}
          </select>
          <input value={day} onChange={(e) => setDay(e.target.value.replace(/\D/g, ""))} inputMode="numeric" placeholder="Day" aria-label="Day of birth" size={4} />
          <input value={year} onChange={(e) => setYear(e.target.value.replace(/\D/g, ""))} inputMode="numeric" placeholder="Year (optional)" aria-label="Year of birth" size={12} />
        </span>
      </fieldset>
      {problem && (
        <p className="notice-error" role="alert">
          {problem}
        </p>
      )}
      <span className="actions">
        <button type="submit" disabled={write.busy}>
          Save the profile
        </button>
      </span>
    </form>
  );
}
