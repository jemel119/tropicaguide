const assert = require("node:assert/strict");
const {
  before,
  after,
  beforeEach,
  test,
} = require("node:test");

const {
  initializeApp,
  deleteApp,
} = require("firebase-admin/app");

const {
  getFirestore,
  Timestamp,
} = require("firebase-admin/firestore");

const {
  processRequestNotifications,
} = require("../notification_commands");

const PROJECT = "demo-tropicaguide";
const TRIP = "notification-trip";

let app;
let db;

before(() => {
  assert.equal(
    process.env.FIRESTORE_EMULATOR_HOST,
    "127.0.0.1:8080",
  );

  app = initializeApp(
    { projectId: PROJECT },
    "notification-tests",
  );

  db = getFirestore(app);
});

beforeEach(async () => {
  const response = await fetch(
    `http://127.0.0.1:8080/emulator/v1/projects/${PROJECT}/databases/(default)/documents`,
    { method: "DELETE" },
  );

  assert.equal(response.ok, true);

  await db.doc(`trips/${TRIP}`).set({
    ownerId: "alice",
    memberIds: ["alice", "bob"],
    revision: 1,
  });

  for (const [uid, role] of [
    ["alice", "owner"],
    ["bob", "editor"],
  ]) {
    await db.doc(`trips/${TRIP}/members/${uid}`).set({
      role,
      invitationStatus: "accepted",
    });
  }
});

after(async () => {
  await db.terminate();
  await deleteApp(app);
});

async function source(
  id = "change",
  {
    kind = "itinerary",
    uid = "alice",
    status = "succeeded",
    action = "update",
    payload = {},
    actorUid = uid,
  } = {},
) {
  const collection = kind === "itinerary"
    ? "itineraryRequests"
    : "collaborationRequests";

  const ref = db.doc(`users/${uid}/${collection}/${id}`);

  await ref.set({
    schemaVersion: 1,
    actorUid,
    tripId: TRIP,
    status,
    action,
    payload,
  });

  return ref;
}

async function inbox(uid) {
  return db.collection(`users/${uid}/notifications`).get();
}

test("An itinerary change notifies other accepted members only", async () => {
  await source();

  const result = await processRequestNotifications(
    db,
    "itinerary",
    "alice",
    "change",
  );

  assert.equal(result.createdCount, 1);
  assert.equal((await inbox("alice")).size, 0);

  const notifications = await inbox("bob");

  assert.equal(notifications.size, 1);

  const saved = notifications.docs[0].data();

  assert.equal(saved.destination, "itinerary");
  assert.equal(saved.tripId, TRIP);
  assert.equal(saved.readAt, null);
  assert.equal(saved.sourceType, "itinerary");
  assert.ok(saved.createdAt instanceof Timestamp);
});

test("Concurrent processing and ten replays create one inbox record", async () => {
  await source();

  const initial = await Promise.all([
    processRequestNotifications(db, "itinerary", "alice", "change"),
    processRequestNotifications(db, "itinerary", "alice", "change"),
  ]);

  assert.equal(
    initial.reduce((sum, result) => sum + result.createdCount, 0),
    1,
  );

  for (let index = 0; index < 10; index++) {
    const result = await processRequestNotifications(
      db,
      "itinerary",
      "alice",
      "change",
    );

    assert.equal(result.createdCount, 0);
  }

  assert.equal((await inbox("bob")).size, 1);
});

test("A replay preserves the user's read timestamp", async () => {
  await source();
  await processRequestNotifications(db, "itinerary", "alice", "change");

  const document = (await inbox("bob")).docs[0];
  const readAt = Timestamp.fromMillis(1_790_000_000_000);

  await document.ref.update({ readAt });

  await processRequestNotifications(db, "itinerary", "alice", "change");

  assert.equal((await inbox("bob")).size, 1);
  assert.equal(
    (await document.ref.get()).data().readAt.toMillis(),
    readAt.toMillis(),
  );
});

test("Pending rejected and forged sources create no notifications", async () => {
  for (const [id, overrides] of [
    ["pending", { status: "pending" }],
    ["rejected", { status: "rejected" }],
    ["forged", { actorUid: "outsider" }],
  ]) {
    await source(id, overrides);

    const result = await processRequestNotifications(
      db,
      "itinerary",
      "alice",
      id,
    );

    assert.equal(result.status, "ignored");
    assert.equal(result.createdCount, 0);
  }

  assert.equal((await inbox("bob")).size, 0);
});

test("Pending and removed members do not receive itinerary notifications", async () => {
  await db.doc(`trips/${TRIP}/members/carol`).set({
    role: "viewer",
    invitationStatus: "pending",
  });

  await db.doc(`trips/${TRIP}/members/dave`).set({
    role: "viewer",
    invitationStatus: "accepted",
  });

  await source();

  await processRequestNotifications(db, "itinerary", "alice", "change");

  assert.equal((await inbox("bob")).size, 1);
  assert.equal((await inbox("carol")).size, 0);
  assert.equal((await inbox("dave")).size, 0);
});

test("A deleting trip creates no new notifications", async () => {
  await source();

  await db.doc(`trips/${TRIP}`).update({
    status: "deleting",
  });

  const result = await processRequestNotifications(
    db,
    "itinerary",
    "alice",
    "change",
  );

  assert.equal(result.status, "ignored");
  assert.equal((await inbox("bob")).size, 0);
});

test("A pending invitation receives an invitation destination", async () => {
  await db.doc(`trips/${TRIP}/members/carol`).set({
    role: "viewer",
    invitationStatus: "pending",
  });

  await db.doc(`users/carol/tripInvites/${TRIP}`).set({
    status: "pending",
  });

  await source("invite", {
    kind: "collaboration",
    action: "invite",
    payload: { targetUid: "carol", role: "viewer" },
  });

  const result = await processRequestNotifications(
    db,
    "collaboration",
    "alice",
    "invite",
  );

  assert.equal(result.createdCount, 1);

  const saved = (await inbox("carol")).docs[0].data();

  assert.equal(saved.destination, "invitations");
  assert.equal(saved.tripId, null);
});

test("An invitation that is no longer pending receives no invitation notification", async () => {
  await db.doc(`trips/${TRIP}/members/carol`).set({
    role: "viewer",
    invitationStatus: "pending",
  });

  await db.doc(`users/carol/tripInvites/${TRIP}`).set({
    status: "revoked",
  });

  await source("invite", {
    kind: "collaboration",
    action: "invite",
    payload: { targetUid: "carol", role: "viewer" },
  });

  const result = await processRequestNotifications(
    db,
    "collaboration",
    "alice",
    "invite",
  );

  assert.equal(result.createdCount, 0);
  assert.equal((await inbox("carol")).size, 0);
});

test("Removal notifications lead to the inbox without linking a protected trip", async () => {
  await db.doc(`trips/${TRIP}`).update({
    memberIds: ["alice"],
  });

  await db.doc(`trips/${TRIP}/members/bob`).delete();

  await source("remove", {
    kind: "collaboration",
    action: "remove",
    payload: { targetUid: "bob" },
  });

  const result = await processRequestNotifications(
    db,
    "collaboration",
    "alice",
    "remove",
  );

  assert.equal(result.createdCount, 1);

  const saved = (await inbox("bob")).docs[0].data();

  assert.equal(saved.destination, "inbox");
  assert.equal(saved.tripId, null);
});

test("Separate source requests remain separate notifications", async () => {
  await source("first");
  await source("second");

  await processRequestNotifications(db, "itinerary", "alice", "first");
  await processRequestNotifications(db, "itinerary", "alice", "second");

  assert.equal((await inbox("bob")).size, 2);
});