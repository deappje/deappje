import { type FormEvent, useState } from "react";
import { describeError, isClientClosed } from "../../core";
import { body, type GroupKind } from "../../core/objects";
import { isQuality, QUALITIES, QUALITY_NOTE, thumbnail } from "../../media/image";
import { useDownload, useRaster } from "../../media/platform";
import { deviceQuality, groupQuality, setGroupQuality } from "../../media/quality";
import { inlineImage } from "../../media/show";
import { navigate } from "../../router";
import { exported } from "../Notices";
import type { SectionProps } from "./data";

/** The months a chat message is kept; the profile's own default is twelve. */
const RETENTION = [
  { months: 0, label: "Never deleted" },
  { months: 1, label: "A month" },
  { months: 3, label: "3 months" },
  { months: 6, label: "6 months" },
  { months: 12, label: "A year" },
  { months: 24, label: "2 years" },
];

/**
 * A group's settings: what every member sees of it (its name, its
 * description, its picture, how long chat messages are kept; for a
 * subgroup, whether it is a side chat), which is the group's profile, and
 * what is this browser's alone, the upload quality for this group.
 */
export function Settings(ctx: SectionProps) {
  const { client, groupId, data, reads } = ctx;
  const download = useDownload();
  const [problem, setProblem] = useState<string | undefined>();
  const [quality, setQuality] = useState(() => groupQuality(groupId) ?? "");

  const chooseQuality = (value: string) => {
    setGroupQuality(groupId, isQuality(value) ? value : undefined);
    setQuality(value);
  };

  const exportIt = (
    <div className="fields">
      <h3>Export</h3>
      <p className="meta">Everything this browser holds of the group, as a ZIP archive to read without the app: a page per section, the objects as data, the thumbnails as images. Full-size files are not in it.</p>
      {problem && <p className="notice-error">{problem}</p>}
      <span className="actions">
        <button type="button" onClick={() => void exported(client, groupId).then(download, (e: unknown) => !isClientClosed(e) && setProblem(describeError(e)))}>
          Export this group
        </button>
      </span>
    </div>
  );

  // A viewer changes nothing of the group and adds no photo to it: there is nothing here to set.
  if (reads) {
    return (
      <>
        <p className="notice">{data.profile?.description || "This group has no description."}</p>
        {exportIt}
      </>
    );
  }

  return (
    <>
      {/* Keyed by the profile as it stands: an edit from another device fills the form. */}
      <ProfileForm key={data.objects.find((o) => o.body.type === "GroupProfile")?.edited_at_ms ?? 0} {...ctx} />
      <SubgroupForm {...ctx} />
      <div className="fields">
        <h3>On this browser</h3>
        <label>
          Upload quality for this group
          <select value={quality} onChange={(e) => chooseQuality(e.target.value)}>
            <option value="">As this browser's: {QUALITIES[deviceQuality()].label}</option>
            {Object.entries(QUALITIES).map(([key, q]) => (
              <option key={key} value={key}>
                {q.label}
              </option>
            ))}
          </select>
        </label>
        <p className="meta">This sets what every member gets of the photos you add here. {QUALITY_NOTE}</p>
      </div>
      {exportIt}
      {data.group?.role === "admin" && <DeleteGroup {...ctx} />}
    </>
  );
}

/** Deleting a group is an admin's, for everyone, and is asked twice with what is lost said first. */
function DeleteGroup({ client, groupId, data, write }: SectionProps) {
  const [asking, setAsking] = useState(false);
  const remove = async () => {
    if (await write.run(() => client.core.deleteGroup(groupId))) navigate("/", true);
  };
  return (
    <div className="fields">
      <h3>Delete this group</h3>
      {asking ? (
        <>
          <p role="alert">
            This deletes {data.profile?.name ?? "the group"} and its subgroups for everyone, with everything in them: the posts and their photos, the chat, the albums, the lists, the notes, the calendar, the polls, the money and the recommendations, and every file on the server. The other members' devices keep what they hold until each forgets it. It cannot be undone.
          </p>
          <span className="actions">
            <button type="button" onClick={() => void remove()} disabled={write.busy}>
              Delete it for everyone
            </button>
            <button type="button" className="link" onClick={() => setAsking(false)}>
              Keep it
            </button>
          </span>
        </>
      ) : (
        <span className="actions">
          <button type="button" className="link" onClick={() => setAsking(true)} disabled={write.busy}>
            Delete this group
          </button>
        </span>
      )}
    </div>
  );
}

/**
 * A subgroup: a group of its own under this one, with its own members and
 * its own keys, so only those invited into it read it. Whoever makes it is
 * its first member and invites the others from there.
 */
function SubgroupForm({ client, groupId, write }: SectionProps) {
  const [name, setName] = useState("");

  const create = async (e: FormEvent) => {
    e.preventDefault();
    const trimmed = name.trim();
    if (!trimmed) return;
    let id: string | undefined;
    const made = await write.run(async () => {
      id = await client.core.createGroup(groupId);
      await client.core.createObject(id, undefined, body("GroupProfile", { name: trimmed, description: "", avatar: [], kind: "Group" }));
    });
    if (made && id) navigate(`/g/${id}`);
  };

  return (
    <form className="fields" onSubmit={create} aria-label="A new subgroup">
      <h3>A new subgroup</h3>
      <p className="meta">A group under this one with members and keys of its own: only those you invite into it read it.</p>
      <label>
        Its name
        <input value={name} onChange={(e) => setName(e.target.value)} disabled={write.busy} />
      </label>
      <span className="actions">
        <button type="submit" disabled={write.busy || !name.trim()}>
          Create the subgroup
        </button>
      </span>
    </form>
  );
}

function ProfileForm({ client, groupId, data, write }: SectionProps) {
  const raster = useRaster();
  const was = data.profile;
  const [name, setName] = useState(was?.name ?? "");
  const [description, setDescription] = useState(was?.description ?? "");
  const [avatar, setAvatar] = useState<number[]>(was?.avatar ?? []);
  const [kind, setKind] = useState<GroupKind>(was?.kind ?? "Group");
  const [retention, setRetention] = useState(was?.message_retention_months ?? 12);
  const [problem, setProblem] = useState<string | undefined>();
  const [round, setRound] = useState(0);

  const pick = async (file: File | undefined) => {
    if (!file) return;
    try {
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
    if (!name.trim()) return setProblem("The group needs a name.");
    setProblem(undefined);
    // One profile per group: made again, it is edited, field by field against what others changed.
    if (await write.run(() => client.core.createObject(groupId, undefined, body("GroupProfile", { name: name.trim(), description: description.trim(), avatar, kind, message_retention_months: retention })))) setRound(round + 1);
  };

  const picture = inlineImage(avatar);
  return (
    <form className="fields plain" onSubmit={save} aria-label="The group">
      <label>
        Name
        <input value={name} onChange={(e) => setName(e.target.value)} disabled={write.busy} />
      </label>
      <label>
        Description
        <textarea value={description} onChange={(e) => setDescription(e.target.value)} rows={2} disabled={write.busy} />
      </label>
      <span className="actions">
        {picture && <img src={picture} alt="The group's picture" className="avatar" />}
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
      {data.group?.parent_group_id && (
        <label>
          This subgroup is
          <select value={kind} onChange={(e) => setKind(e.target.value as GroupKind)} disabled={write.busy}>
            <option value="Group">A group of its own, with everything a group has</option>
            <option value="Chat">A side chat of the group it belongs to</option>
          </select>
        </label>
      )}
      <label>
        Chat messages are kept
        <select value={retention} onChange={(e) => setRetention(Number(e.target.value))} disabled={write.busy}>
          {!RETENTION.some((r) => r.months === retention) && <option value={retention}>{retention} months</option>}
          {RETENTION.map((r) => (
            <option key={r.months} value={r.months}>
              {r.label}
            </option>
          ))}
        </select>
      </label>
      {problem && (
        <p className="notice-error" role="alert">
          {problem}
        </p>
      )}
      <span className="actions">
        <button type="submit" disabled={write.busy}>
          Save the group
        </button>
      </span>
    </form>
  );
}
