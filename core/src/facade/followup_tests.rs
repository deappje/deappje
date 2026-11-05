//! What the shells hit while building every screen, through the whole
//! facade: devices over the in-memory server, nothing mocked
//! (`docs/01-deappje/03-testing.md`, F18, F19, F36-F38, F44).

use uuid::Uuid;

use super::derived_tests::{BOB, CARL, Device, NOON, api_code, two_in_a_group};
use super::*;
use crate::harness::{ServerPart, block_on};

fn post(text: &str) -> ObjectBody {
    ObjectBody::Post(Post { text: text.into() })
}

fn pending(device: &Device, g: Uuid) -> Vec<Uuid> {
    block_on(device.core.list_objects(g)).into_iter().filter(|o| o.pending).map(|o| o.id).collect()
}

// ---- F18: parts of the server down, and no network at all ----

#[test]
fn f18_each_part_of_the_server_can_be_down_by_itself() {
    let (server, a, _b, g) = two_in_a_group();
    let album = a.create(g, None, ObjectBody::Album(Album { title: "Summer".into(), cover_photo_id: None }));
    let photo = a.create(g, Some(album), ObjectBody::Photo(Photo { width: 4, height: 3, ..Default::default() }));
    let file = block_on(a.core.upload_file(g, photo, "full".into(), vec![7; 100])).unwrap();
    a.sync();
    let other = a.create(g, Some(album), ObjectBody::Photo(Photo { width: 4, height: 3, ..Default::default() }));
    let unavailable = |result: Result<(), CoreError>| assert_eq!(api_code(result), "unavailable");

    // Presigning down: no upload, no download; the rest goes on.
    server.set_outage_of(ServerPart::Storage, true);
    unavailable(block_on(a.core.upload_file(g, other, "full".into(), vec![1; 10])).map(|_| ()));
    unavailable(block_on(a.core.download_file(g, photo, file.clone())).map(|_| ()));
    assert!(!server.bucket_has(&blob_key(g, other, "full")));
    a.sync();
    server.set_outage_of(ServerPart::Storage, false);

    // The bucket down: the presign answers, the bytes do not move, and a
    // file that is there is not told gone.
    server.set_outage_of(ServerPart::Bucket, true);
    unavailable(block_on(a.core.upload_file(g, other, "full".into(), vec![1; 10])).map(|_| ()));
    unavailable(block_on(a.core.download_file(g, photo, file.clone())).map(|_| ()));
    assert!(!server.bucket_has(&blob_key(g, other, "full")));
    server.set_outage_of(ServerPart::Bucket, false);
    assert_eq!(block_on(a.core.download_file(g, photo, file.clone())).unwrap(), vec![7; 100]);
    assert_eq!(api_code(block_on(a.core.download_file(g, other, FileRef { slot: "full".into(), ..Default::default() }))), "not_found", "a file that was never there");

    // The group service down: the lists fail and so does a sync, which
    // starts with the groups; what the device holds is still read.
    server.set_outage_of(ServerPart::Group, true);
    unavailable(block_on(a.core.list_groups()).map(|_| ()));
    unavailable(block_on(a.core.list_members(g)).map(|_| ()));
    unavailable(block_on(a.core.sync()).map(|_| ()));
    assert!(block_on(a.core.read_object(g, photo)).is_some());
    server.set_outage_of(ServerPart::Group, false);

    // The device service down stops a sync at the keys; the relay down
    // fails each group's sync and says so per group.
    server.set_outage_of(ServerPart::Device, true);
    unavailable(block_on(a.core.sync()).map(|_| ()));
    server.set_outage_of(ServerPart::Device, false);
    server.set_outage_of(ServerPart::Relay, true);
    let report = block_on(a.core.sync()).unwrap();
    assert!(!report.failed.is_empty() && report.failed.iter().all(|f| f.contains("Unavailable")), "{report:?}");
    server.set_outage_of(ServerPart::Relay, false);

    // Kratos down: the session cannot be asked about; it is not ended.
    server.set_outage_of(ServerPart::Kratos, true);
    assert!(matches!(block_on(a.core.restore_session()), Err(CoreError::Login { .. })));
    server.set_outage_of(ServerPart::Kratos, false);
    assert!(block_on(a.core.restore_session()).unwrap().is_some());

    // No network at all: nothing answers, and everything is back after.
    let late = a.create(g, None, post("written in a tunnel"));
    server.set_offline(true);
    unavailable(block_on(a.core.sync()).map(|_| ()));
    unavailable(block_on(a.core.list_groups()).map(|_| ()));
    unavailable(block_on(a.core.upload_file(g, other, "full".into(), vec![1; 10])).map(|_| ()));
    unavailable(block_on(a.core.download_file(g, photo, file.clone())).map(|_| ()));
    assert!(block_on(a.core.restore_session()).is_err());
    assert_eq!(pending(&a, g), vec![late], "the outbox keeps the write");
    server.set_offline(false);
    let report = a.sync();
    assert!(report.changed.contains(&g) && pending(&a, g).is_empty());

    // `set_outage` means what it did: the relay and the device service.
    server.set_outage(true);
    unavailable(block_on(a.core.sync()).map(|_| ()));
    assert!(block_on(a.core.list_groups()).is_ok() && block_on(a.core.list_members(g)).is_ok());
    assert_eq!(block_on(a.core.download_file(g, photo, file)).unwrap(), vec![7; 100]);
    server.set_outage(false);
    a.sync();
}

// ---- F36: who may put a file into the bucket ----

#[test]
fn f36_a_viewers_upload_is_refused_before_anything_is_sent() {
    let (server, a, b, g) = two_in_a_group();
    let album = a.create(g, None, ObjectBody::Album(Album { title: "Summer".into(), cover_photo_id: None }));
    let photo = a.create(g, Some(album), ObjectBody::Photo(Photo { width: 4, height: 3, ..Default::default() }));
    a.sync();
    block_on(a.core.set_member_role(g, BOB, "viewer".into())).unwrap();
    b.sync();
    let key = blob_key(g, photo, "full");

    // A viewer's upload is refused like every write of theirs, and
    // nothing reaches the bucket.
    assert!(matches!(block_on(b.core.upload_file(g, photo, "full".into(), vec![7; 100])), Err(CoreError::Forbidden { .. })));
    assert!(!server.bucket_has(&key));

    // A member's lands; the viewer reads it.
    let file = block_on(a.core.upload_file(g, photo, "full".into(), vec![7; 100])).unwrap();
    assert!(server.bucket_has(&key));
    a.edit(g, photo, ObjectBody::Photo(Photo { width: 4, height: 3, full: Some(file.clone()), ..Default::default() }));
    a.sync();
    b.sync();
    assert_eq!(block_on(b.core.download_file(g, photo, file)).unwrap(), vec![7; 100]);

    // Promoted, the same upload goes.
    block_on(a.core.set_member_role(g, BOB, "member".into())).unwrap();
    b.sync();
    block_on(b.core.upload_file(g, photo, "file".into(), vec![8; 10])).unwrap();
    assert!(server.bucket_has(&blob_key(g, photo, "file")));

    // What the storage service refuses, the model refuses the same: a
    // slot it does not know, a file over the slot's cap, a stranger.
    assert_eq!(api_code(block_on(a.core.upload_file(g, photo, "thumb".into(), vec![1]))), "invalid_argument");
    assert_eq!(api_code(block_on(a.core.upload_file(g, photo, "FULL".into(), vec![1]))), "invalid_argument");
    let over = vec![0; crate::harness::SLOT_MAX_BYTES as usize - 39];
    assert_eq!(api_code(block_on(a.core.upload_file(g, photo, "full".into(), over))), "invalid_argument", "one byte over the cap once sealed");
    let c = Device::new(&server, 3, CARL, NOON);
    assert_eq!(api_code(block_on(c.core.upload_file(g, photo, "full".into(), vec![1]))), "permission_denied");
    assert_eq!(api_code(block_on(c.core.download_file(g, photo, FileRef { slot: "full".into(), ..Default::default() }))), "permission_denied");
}

// ---- F38: a note open across a sync ----

#[test]
fn f38_a_note_session_saves_against_what_the_editor_started_from() {
    let (_server, a, b, g) = two_in_a_group();
    let note = a.create(g, None, ObjectBody::Note(Note { title: "List".into() }));
    assert!(block_on(a.core.save_note(g, note, "milk\n".into())).unwrap());
    a.sync();
    b.sync();

    // Bob opens the note and types above the first line while Anna adds a
    // line below it; Bob's sync pulls hers under his open editor.
    let open = block_on(b.core.open_note(g, note)).unwrap();
    assert_eq!((open.text.as_str(), open.saved, open.merged), ("milk\n", false, false));
    assert!(block_on(a.core.save_note(g, note, "milk\nbread\n".into())).unwrap());
    a.sync();
    b.sync();
    assert_eq!(block_on(b.core.read_note(g, note)).unwrap(), "milk\nbread\n");

    // The session's save is an update against what the editor started
    // from: both changes stand, and the answer is what the editor shows
    // now. (`save_note` with the same text would have deleted Anna's
    // line: it diffs against the note as it is.)
    let saved = block_on(b.core.save_note_session(open.session_id, "eggs\nmilk\n".into())).unwrap();
    assert_eq!((saved.text.as_str(), saved.saved, saved.merged), ("eggs\nmilk\nbread\n", true, true));
    assert_ne!(saved.session_id, open.session_id);
    assert_eq!(block_on(b.core.read_note(g, note)).unwrap(), "eggs\nmilk\nbread\n");

    // Continuing from the answer: the next save adds only what was typed
    // since, and one with nothing new writes nothing.
    let next = block_on(b.core.save_note_session(saved.session_id, "eggs\nmilk\nbread\ntea\n".into())).unwrap();
    assert_eq!((next.text.as_str(), next.saved, next.merged), ("eggs\nmilk\nbread\ntea\n", true, false));
    let idle = block_on(b.core.save_note_session(next.session_id, "eggs\nmilk\nbread\ntea\n".into())).unwrap();
    assert_eq!((idle.saved, idle.merged), (false, false));
    b.sync();
    a.sync();
    assert_eq!(block_on(a.core.read_note(g, note)).unwrap(), "eggs\nmilk\nbread\ntea\n");

    // The person typed on while a save ran: the editor keeps the session
    // it saved from, which now stands on that save, so the second save
    // adds only the rest and nothing is written twice.
    let session = block_on(a.core.open_note(g, note)).unwrap();
    assert!(block_on(b.core.save_note(g, note, "eggs\nmilk\nbread\ntea\nsalt\n".into())).unwrap());
    b.sync();
    a.sync();
    let first = block_on(a.core.save_note_session(session.session_id, "CAKE\neggs\nmilk\nbread\ntea\n".into())).unwrap();
    assert_eq!(first.text, "CAKE\neggs\nmilk\nbread\ntea\nsalt\n");
    let second = block_on(a.core.save_note_session(session.session_id, "CAKE\njam\neggs\nmilk\nbread\ntea\n".into())).unwrap();
    assert_eq!(second.text, "CAKE\njam\neggs\nmilk\nbread\ntea\nsalt\n");
    block_on(a.core.close_note_session(first.session_id));
    block_on(a.core.close_note_session(session.session_id));
    a.sync();
    b.sync();
    assert_eq!(block_on(b.core.read_note(g, note)).unwrap(), "CAKE\njam\neggs\nmilk\nbread\ntea\nsalt\n");

    // Two editors open offline at once merge like two `save_note`s (F26).
    let (sa, sb) = (block_on(a.core.open_note(g, note)).unwrap(), block_on(b.core.open_note(g, note)).unwrap());
    block_on(a.core.save_note_session(sa.session_id, format!("{}a\n", sa.text))).unwrap();
    block_on(b.core.save_note_session(sb.session_id, format!("top\n{}", sb.text))).unwrap();
    a.sync();
    b.sync();
    a.sync();
    let merged = block_on(a.core.read_note(g, note)).unwrap();
    assert_eq!(merged, format!("top\n{}a\n", sa.text));
    assert_eq!(block_on(b.core.read_note(g, note)).unwrap(), merged);

    // A closed session, one that never was, a post that is no note, a
    // viewer's save and a note that is gone.
    assert!(matches!(block_on(a.core.save_note_session(session.session_id, "x".into())), Err(CoreError::Invalid { .. })));
    assert!(matches!(block_on(a.core.save_note_session(Uuid::from_u128(5), "x".into())), Err(CoreError::Invalid { .. })));
    let other = a.create(g, None, post("no note"));
    assert!(matches!(block_on(a.core.open_note(g, other)), Err(CoreError::Unknown { .. })));
    let viewer = block_on(b.core.open_note(g, note)).unwrap();
    block_on(a.core.set_member_role(g, BOB, "viewer".into())).unwrap();
    b.sync();
    assert!(matches!(block_on(b.core.save_note_session(viewer.session_id, "no".into())), Err(CoreError::Forbidden { .. })));
    assert_eq!(block_on(b.core.open_note(g, note)).unwrap().text, merged, "a viewer reads");
    let last = block_on(a.core.open_note(g, note)).unwrap();
    block_on(a.core.delete_object(g, note)).unwrap();
    assert!(matches!(block_on(a.core.save_note_session(last.session_id, "late".into())), Err(CoreError::Unknown { .. })));

    // The core keeps the newest sessions only.
    let note = a.create(g, None, ObjectBody::Note(Note { title: "Many".into() }));
    let first = block_on(a.core.open_note(g, note)).unwrap();
    for _ in 0..NOTE_SESSIONS {
        block_on(a.core.open_note(g, note)).unwrap();
    }
    assert!(matches!(block_on(a.core.save_note_session(first.session_id, "x".into())), Err(CoreError::Invalid { .. })));
}

// ---- F44: a write the server refuses for good ----

#[test]
fn f44_a_write_the_server_refuses_for_good_leaves_the_outbox_and_is_told() {
    let (server, a, b, g) = two_in_a_group();
    let list = a.create(g, None, ObjectBody::TodoList(TodoList { title: "Groceries".into() }));
    let mine = b.create(g, None, post("Bob's post"));
    b.sync();
    a.sync();
    let reply = a.create(g, Some(mine), ObjectBody::Comment(Comment { text: "under Bob's".into() }));
    a.sync();
    b.sync();
    let before = block_on(b.core.list_objects(g));

    // Bob, offline: a new post, a renamed list, and his post deleted with
    // Anna's comment under it. Meanwhile Anna makes him a viewer.
    let written = b.create(g, None, post("written offline"));
    b.edit(g, list, ObjectBody::TodoList(TodoList { title: "Renamed offline".into() }));
    block_on(b.core.delete_object(g, mine)).unwrap();
    assert!(block_on(b.core.read_object(g, reply)).is_none(), "the cascade");
    block_on(a.core.set_member_role(g, BOB, "viewer".into())).unwrap();

    // The sync does not fail: every write is refused for good, named with
    // why, and the objects are as the server has them.
    let report = b.sync();
    let mut refused = report.writes_refused.clone();
    refused.sort_by_key(|r| [written, list, mine, reply].iter().position(|id| *id == r.object_id));
    let told: Vec<(Uuid, &str, Option<&ObjectBody>)> = refused.iter().map(|r| (r.object_id, r.write.as_str(), r.body.as_ref())).collect();
    assert_eq!(
        told,
        vec![
            (written, "create", Some(&post("written offline"))),
            (list, "edit", Some(&ObjectBody::TodoList(TodoList { title: "Renamed offline".into() }))),
            (mine, "delete", None),
            (reply, "delete", None),
        ],
        "{report:?}"
    );
    assert!(refused.iter().all(|r| r.group_id == g && r.reason.contains("viewer")), "{refused:?}");
    assert_eq!(report.changed, vec![g]);
    assert!(pending(&b, g).is_empty());
    assert_eq!(block_on(b.core.list_objects(g)), before, "what Bob holds is what the server has");
    assert!(block_on(b.core.read_object(g, written)).is_none());

    // The group goes on syncing; nothing is told twice; a viewer's next
    // write is refused before the outbox.
    let later = a.create(g, None, post("after"));
    a.sync();
    let report = b.sync();
    assert!(report.writes_refused.is_empty(), "{report:?}");
    assert!(block_on(b.core.read_object(g, later)).is_some());
    assert!(matches!(block_on(b.core.create_object(g, None, post("no"))), Err(CoreError::Forbidden { .. })));
    assert_eq!(block_on(a.core.list_objects(g)).len(), block_on(b.core.list_objects(g)).len());

    // What may still land stays: an outage keeps a member's write in the
    // outbox, and the next sync sends it.
    let offline = a.create(g, None, post("during the outage"));
    server.set_outage(true);
    assert_eq!(api_code(block_on(a.core.sync())), "unavailable");
    assert_eq!(pending(&a, g), vec![offline]);
    server.set_outage(false);
    let report = a.sync();
    assert!(report.writes_refused.is_empty() && pending(&a, g).is_empty(), "{report:?}");

    // A restart between the write and the refusal changes nothing: the
    // outbox, and what a refused delete puts back, are in the storage.
    block_on(a.core.set_member_role(g, BOB, "member".into())).unwrap();
    b.sync();
    block_on(b.core.delete_object(g, mine)).unwrap();
    block_on(a.core.set_member_role(g, BOB, "viewer".into())).unwrap();
    let reopened = b.reopened(&server);
    let report = block_on(reopened.sync()).unwrap();
    assert_eq!(report.writes_refused.iter().map(|r| r.write.as_str()).collect::<Vec<_>>(), vec!["delete", "delete"], "{report:?}");
    assert!(block_on(reopened.read_object(g, mine)).is_some() && block_on(reopened.read_object(g, reply)).is_some());
}
