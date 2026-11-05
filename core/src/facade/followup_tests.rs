//! What the shells hit while building every screen, through the whole
//! facade: devices over the in-memory server, nothing mocked
//! (`docs/01-deappje/03-testing.md`, F18, F19, F36-F38, F44).

use uuid::Uuid;

use super::derived_tests::{BOB, Device, api_code, two_in_a_group};
use super::*;
use crate::harness::block_on;

fn post(text: &str) -> ObjectBody {
    ObjectBody::Post(Post { text: text.into() })
}

fn pending(device: &Device, g: Uuid) -> Vec<Uuid> {
    block_on(device.core.list_objects(g)).into_iter().filter(|o| o.pending).map(|o| o.id).collect()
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
