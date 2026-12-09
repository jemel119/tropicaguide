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
  FieldValue,
  Timestamp,
} = require("firebase-admin/firestore");

const {
  processCollaborationRequest,
} = require("../collaboration_commands");

const PROJECT = "demo-tropicaguide";
const TRIP = "collaboration-trip";

let app;
let db;

before(() => {
  assert.equal(
    process.env.FIRESTORE_EMULATOR_HOST,
    "127.0.0.1:8080",
  );

  app = initializeApp(
    { projectId: PROJECT },
    "collaboration-tests",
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
    title: "Atlanta weekend",
    ownerId: "alice",
    memberIds: ["alice"],
    revision: 1,
  });

  await db.doc(`trips/${TRIP}/members/alice`).set({
    role: "owner",
    invitationStatus: "accepted",
    planningPreferences: null,
  });
});

after(async () => {
  await db.terminate();
  await deleteApp(app);
});

async function request(
  id,
  {
    uid = "alice",
    action = "invite",
    revision = 1,
    payload = { targetUid: "bob", role: "editor" },
  } = {},
) {
  await db.doc(
    `users/${uid}/collaborationRequests/${id}`,
  ).set({
    schemaVersion: 1,
    actorUid: uid,
    tripId: TRIP,
    action,
    expectedRevision: revision,
    payload,
    status: "pending",
    createdAt: FieldValue.serverTimestamp(),
  });

  return processCollaborationRequest(db, uid, id);
}

async function trip() {
  return (await db.doc(`trips/${TRIP}`).get()).data();
}

async function member(uid) {
  return (await db.doc(`trips/${TRIP}/members/${uid}`).get()).data();
}

async function invitation(uid) {
  return (await db.doc(`users/${uid}/tripInvites/${TRIP}`).get()).data();
}

async function accept(uid = "bob", id = "accept") {
  return request(id, {
    uid,
    action: "accept",
    revision: null,
    payload: {},
  });
}

test("An invitation creates pending records without granting membership", async () => {
  const result = await request("invite");

  assert.equal(result.status, "succeeded");
  assert.equal((await member("bob")).invitationStatus, "pending");
  assert.equal((await member("bob")).planningPreferences, null);
  assert.equal((await invitation("bob")).status, "pending");
  assert.deepEqual((await trip()).memberIds, ["alice"]);
  assert.equal((await trip()).revision, 2);
  assert.ok((await invitation("bob")).expiresAt.toMillis() > Date.now());
});

test("Accepting an invitation grants membership atomically", async () => {
  await request("invite");

  const result = await accept();

  assert.equal(result.status, "succeeded");
  assert.equal((await member("bob")).invitationStatus, "accepted");
  assert.equal((await invitation("bob")).status, "accepted");
  assert.deepEqual((await trip()).memberIds, ["alice", "bob"]);
  assert.equal((await trip()).revision, 3);
});

test("Ten replays of acceptance do not duplicate membership", async () => {
  await request("invite");
  await accept();

  for (let index = 0; index < 10; index++) {
    assert.equal(
      (await processCollaborationRequest(db, "bob", "accept")).status,
      "succeeded",
    );
  }

  assert.deepEqual((await trip()).memberIds, ["alice", "bob"]);
  assert.equal((await trip()).revision, 3);
});

test("An expired invitation cannot grant membership", async () => {
  await request("invite");

  const expired = Timestamp.fromMillis(Date.now() - 60_000);

  await db.doc(`trips/${TRIP}/members/bob`).update({
    expiresAt: expired,
  });

  await db.doc(`users/bob/tripInvites/${TRIP}`).update({
    expiresAt: expired,
  });

  const result = await accept();

  assert.equal(result.status, "rejected");
  assert.match(result.error, /expired/);
  assert.deepEqual((await trip()).memberIds, ["alice"]);
  assert.equal((await member("bob")).invitationStatus, "pending");
  assert.equal((await trip()).revision, 2);
});

test("Declining deletes pending membership and records the response", async () => {
  await request("invite");

  const result = await request("decline", {
    uid: "bob",
    action: "decline",
    revision: null,
    payload: {},
  });

  assert.equal(result.status, "succeeded");
  assert.equal(await member("bob"), undefined);
  assert.equal((await invitation("bob")).status, "declined");
  assert.deepEqual((await trip()).memberIds, ["alice"]);
  assert.equal((await trip()).revision, 3);
});

test("An editor cannot invite another account", async () => {
  await request("invite");
  await accept();

  const result = await request("editor-invite", {
    uid: "bob",
    revision: 3,
    payload: { targetUid: "carol", role: "viewer" },
  });

  assert.equal(result.status, "rejected");
  assert.match(result.error, /Only the trip owner/);
  assert.equal(await member("carol"), undefined);
  assert.equal((await trip()).revision, 3);
});

test("Only the intended recipient can accept an invitation", async () => {
  await request("invite");

  const result = await accept("carol", "wrong-recipient");

  assert.equal(result.status, "rejected");
  assert.equal((await member("bob")).invitationStatus, "pending");
  assert.deepEqual((await trip()).memberIds, ["alice"]);
});

test("The owner can change an accepted member's role and remove them", async () => {
  await request("invite");
  await accept();

  const changed = await request("role", {
    action: "setRole",
    revision: 3,
    payload: { targetUid: "bob", role: "viewer" },
  });

  assert.equal(changed.status, "succeeded");
  assert.equal((await member("bob")).role, "viewer");
  assert.equal((await invitation("bob")).role, "viewer");

  const removed = await request("remove", {
    action: "remove",
    revision: 4,
    payload: { targetUid: "bob" },
  });

  assert.equal(removed.status, "succeeded");
  assert.equal(await member("bob"), undefined);
  assert.equal((await invitation("bob")).status, "revoked");
  assert.deepEqual((await trip()).memberIds, ["alice"]);
  assert.equal((await trip()).revision, 5);
});

test("The owner's membership cannot be removed", async () => {
  const result = await request("remove-owner", {
    action: "remove",
    payload: { targetUid: "alice" },
  });

  assert.equal(result.status, "rejected");
  assert.match(result.error, /owner's membership/);
  assert.equal((await member("alice")).role, "owner");
  assert.deepEqual((await trip()).memberIds, ["alice"]);
  assert.equal((await trip()).revision, 1);
});

test("Pending invitations count toward the four-person limit", async () => {
  for (const [index, uid] of ["bob", "carol", "dave"].entries()) {
    assert.equal(
      (await request(`invite-${uid}`, {
        revision: index + 1,
        payload: { targetUid: uid, role: "viewer" },
      })).status,
      "succeeded",
    );
  }

  const result = await request("fifth-person", {
    revision: 4,
    payload: { targetUid: "erin", role: "viewer" },
  });

  assert.equal(result.status, "rejected");
  assert.match(result.error, /four people/);
  assert.equal(await member("erin"), undefined);
  assert.equal((await trip()).revision, 4);
});

test("Competing owner requests at one revision produce one conflict", async () => {
  const results = await Promise.all([
    request("invite-bob"),
    request("invite-carol", {
      payload: { targetUid: "carol", role: "viewer" },
    }),
  ]);

  assert.deepEqual(
    results.map((result) => result.status).sort(),
    ["rejected", "succeeded"],
  );

  assert.match(
    results.find((result) => result.status === "rejected").error,
    /trip changed/,
  );

  assert.equal(
    (await db.collection(`trips/${TRIP}/members`).get()).size,
    2,
  );
  assert.equal((await trip()).revision, 2);
});