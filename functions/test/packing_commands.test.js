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
} = require("firebase-admin/firestore");

const {
  processPackingRequest,
} = require("../packing_commands");

const PROJECT = "demo-tropicaguide";
const TRIP = "packing-trip";

let app;
let db;

before(() => {
  assert.equal(
    process.env.FIRESTORE_EMULATOR_HOST,
    "127.0.0.1:8080",
  );

  app = initializeApp(
    { projectId: PROJECT },
    "packing-tests",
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

async function request(
  id,
  {
    uid = "alice",
    action = "add",
    revision = null,
    payload = { label: "Water bottle", quantity: 1 },
  } = {},
) {
  await db.doc(`users/${uid}/packingRequests/${id}`).set({
    schemaVersion: 1,
    actorUid: uid,
    tripId: TRIP,
    action,
    expectedRevision: revision,
    payload,
    status: "pending",
    createdAt: FieldValue.serverTimestamp(),
  });

  return processPackingRequest(db, uid, id);
}

async function items() {
  return db.collection(`trips/${TRIP}/packingItems`).get();
}

async function item(id) {
  return (await db.doc(`trips/${TRIP}/packingItems/${id}`).get()).data();
}

async function stateRevision() {
  const snapshot = await db.doc(`trips/${TRIP}/packing/state`).get();
  return snapshot.exists ? snapshot.data().revision : 0;
}

test("Adding an item stores its normalized name and initial state", async () => {
  const result = await request("add", {
    payload: { label: "  Water   bottle  ", quantity: 2 },
  });

  assert.equal(result.status, "succeeded");

  const saved = await item(result.itemId);

  assert.equal(saved.label, "Water bottle");
  assert.equal(saved.nameKey, "water bottle");
  assert.equal(saved.quantity, 2);
  assert.equal(saved.packed, false);
  assert.equal(saved.assignedTo, null);
  assert.equal(saved.revision, 1);
  assert.equal(await stateRevision(), 1);
});

test("Equivalent Unicode and case variants do not create another item", async () => {
  const first = await request("first", {
    payload: { label: "Ｗａｔｅｒ bottle", quantity: 2 },
  });

  const second = await request("second", {
    payload: { label: " WATER   BOTTLE ", quantity: 9 },
  });

  assert.equal(first.status, "succeeded");
  assert.equal(second.status, "succeeded");
  assert.equal(second.duplicate, true);
  assert.equal(first.itemId, second.itemId);
  assert.equal((await items()).size, 1);
  assert.equal((await item(first.itemId)).quantity, 2);
  assert.equal(await stateRevision(), 1);
});

test("Ten replays preserve one item and one state change", async () => {
  const first = await request("replay");

  for (let index = 0; index < 10; index++) {
    assert.equal(
      (await processPackingRequest(db, "alice", "replay")).status,
      "succeeded",
    );
  }

  assert.equal((await items()).size, 1);
  assert.equal((await item(first.itemId)).quantity, 1);
  assert.equal(await stateRevision(), 1);
});

test("Simultaneous equivalent additions create one item", async () => {
  const results = await Promise.all([
    request("alice-add"),
    request("bob-add", {
      uid: "bob",
      payload: { label: "water BOTTLE", quantity: 3 },
    }),
  ]);

  assert.ok(results.every((result) => result.status === "succeeded"));
  assert.equal(results[0].itemId, results[1].itemId);
  assert.equal(
    results.filter((result) => result.duplicate === true).length,
    1,
  );
  assert.equal((await items()).size, 1);
  assert.equal(await stateRevision(), 1);
});

test("Competing updates at the same item revision cannot overwrite each other", async () => {
  const added = await request("add");

  const results = await Promise.all([
    request("quantity", {
      action: "setQuantity",
      revision: 1,
      payload: { itemId: added.itemId, quantity: 4 },
    }),
    request("packed", {
      uid: "bob",
      action: "setPacked",
      revision: 1,
      payload: { itemId: added.itemId, packed: true },
    }),
  ]);

  assert.deepEqual(
    results.map((result) => result.status).sort(),
    ["rejected", "succeeded"],
  );
  assert.match(
    results.find((result) => result.status === "rejected").error,
    /changed or was removed/,
  );
  assert.equal((await item(added.itemId)).revision, 2);
  assert.equal(await stateRevision(), 2);
});

test("Updates to different items both persist", async () => {
  const first = await request("first");
  const second = await request("second", {
    payload: { label: "Hat", quantity: 1 },
  });

  const firstRevision = (await item(first.itemId)).revision;
  const secondRevision = (await item(second.itemId)).revision;

  const results = await Promise.all([
    request("update-first", {
      action: "setPacked",
      revision: firstRevision,
      payload: { itemId: first.itemId, packed: true },
    }),
    request("update-second", {
      uid: "bob",
      action: "setQuantity",
      revision: secondRevision,
      payload: { itemId: second.itemId, quantity: 3 },
    }),
  ]);

  assert.ok(results.every((result) => result.status === "succeeded"));
  assert.equal((await item(first.itemId)).packed, true);
  assert.equal((await item(second.itemId)).quantity, 3);
  assert.equal(await stateRevision(), 4);
});

test("Deleting and recreating an item cannot revive an old revision", async () => {
  const original = await request("original");

  assert.equal(
    (await request("remove", {
      action: "remove",
      revision: 1,
      payload: { itemId: original.itemId },
    })).status,
    "succeeded",
  );

  const recreated = await request("recreate");

  assert.equal(recreated.itemId, original.itemId);
  assert.equal((await item(recreated.itemId)).revision, 3);

  const stale = await request("stale", {
    action: "setPacked",
    revision: 1,
    payload: { itemId: original.itemId, packed: true },
  });

  assert.equal(stale.status, "rejected");
  assert.equal((await item(recreated.itemId)).packed, false);
  assert.equal(await stateRevision(), 3);
});

test("Assignment accepts current members and rejects outsiders", async () => {
  const added = await request("add");

  const assigned = await request("assign-member", {
    action: "assign",
    revision: 1,
    payload: { itemId: added.itemId, assignedTo: "bob" },
  });

  assert.equal(assigned.status, "succeeded");
  assert.equal((await item(added.itemId)).assignedTo, "bob");

  const rejected = await request("assign-outsider", {
    action: "assign",
    revision: 2,
    payload: { itemId: added.itemId, assignedTo: "outsider" },
  });

  assert.equal(rejected.status, "rejected");
  assert.equal((await item(added.itemId)).assignedTo, "bob");
  assert.equal(await stateRevision(), 2);
});

test("Viewers and removed members cannot change packing items", async () => {
  await db.doc(`trips/${TRIP}/members/bob`).update({
    role: "viewer",
  });

  assert.equal(
    (await request("viewer", { uid: "bob" })).status,
    "rejected",
  );

  await db.doc(`trips/${TRIP}`).update({
    memberIds: ["alice"],
  });

  await db.doc(`trips/${TRIP}/members/bob`).delete();

  assert.equal(
    (await request("removed", { uid: "bob" })).status,
    "rejected",
  );

  assert.equal((await items()).size, 0);
  assert.equal(await stateRevision(), 0);
});

test("Invalid quantities are rejected and boundary quantities are accepted", async () => {
  for (const [index, quantity] of [0, -1, 1000, 1.5, "2"].entries()) {
    assert.equal(
      (await request(`invalid-${index}`, {
        payload: { label: `Invalid ${index}`, quantity },
      })).status,
      "rejected",
    );
  }

  for (const quantity of [1, 999]) {
    assert.equal(
      (await request(`valid-${quantity}`, {
        payload: { label: `Boundary ${quantity}`, quantity },
      })).status,
      "succeeded",
    );
  }

  assert.equal((await items()).size, 2);
});