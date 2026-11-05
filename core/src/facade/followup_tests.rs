//! What the shells hit while building every screen, through the whole
//! facade: devices over the in-memory server, nothing mocked
//! (`docs/01-deappje/03-testing.md`, F18, F19, F36-F38, F44).

use uuid::Uuid;

use super::derived_tests::{BOB, CARL, Device, NOON, api_code, two_in_a_group};
use super::*;
use crate::harness::block_on;

fn post(text: &str) -> ObjectBody {
    ObjectBody::Post(Post { text: text.into() })
}

fn pending(device: &Device, g: Uuid) -> Vec<Uuid> {
    block_on(device.core.list_objects(g)).into_iter().filter(|o| o.pending).map(|o| o.id).collect()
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
