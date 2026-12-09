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
  processItineraryRequest,
} = require("../itinerary_commands");

const PROJECT = "demo-tropicaguide";
const TRIP = "test-trip";

let app;
let db;

before(() => {
  assert.equal(
    process.env.FIRESTORE_EMULATOR_HOST,
    "127.0.0.1:8080",
  );

  app = initializeApp(
    { projectId: PROJECT },
    "itinerary-tests",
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
    startDate: "2026-12-10",
    endDate: "2026-12-12",
    revision: 1,
    orderedStopIds: [],
  });

  for (const [uid, role] of [
    ["alice", "owner"],
    ["bob", "editor"],
  ]) {
    await db.doc(`trips/${TRIP}/members/${uid}`).set({
      role,
      invitationStatus: "accepted",
      planningPreferences: null,
    });
  }
});

after(async () => {
  await db.terminate();
  await deleteApp(app);
});

function activity(overrides = {}) {
  return {
    activityId: "custom-walk",
    title: "Morning walk",
    date: "2026-12-10",
    startMinute: 540,
    durationMinutes: 60,
    costCents: 0,
    ...overrides,
  };
}

async function request(
  id,
  {
    uid = "alice",
    revision = 1,
    action = "add",
    payload = { stop: activity() },
  } = {},
) {
  const ref = db.doc(
    `users/${uid}/itineraryRequests/${id}`,
  );

  await ref.set({
    schemaVersion: 1,
    actorUid: uid,
    tripId: TRIP,
    expectedRevision: revision,
    action,
    payload,
    status: "pending",
    createdAt: FieldValue.serverTimestamp(),
  });

  return ref;
}

async function trip() {
  return (await db.doc(`trips/${TRIP}`).get()).data();
}

async function stops() {
  return db.collection(`trips/${TRIP}/stops`).get();
}

test("Adding a stop advances the trip and completes the request", async () => {
  const ref = await request("add-one");

  const result = await processItineraryRequest(db, "alice", "add-one");

  assert.equal(result.status, "succeeded");
  assert.equal(result.resultRevision, 2);

  const savedTrip = await trip();
  const savedStops = await stops();

  assert.equal(savedTrip.revision, 2);
  assert.equal(savedStops.size, 1);
  assert.deepEqual(
    savedTrip.orderedStopIds,
    [savedStops.docs[0].id],
  );
  assert.equal(savedStops.docs[0].data().title, "Morning walk");
  assert.equal((await ref.get()).data().status, "succeeded");
});

test("Ten replays of one request create exactly one stop", async () => {
  await request("replayed");

  for (let index = 0; index < 10; index++) {
    const result = await processItineraryRequest(
      db,
      "alice",
      "replayed",
    );

    assert.equal(result.status, "succeeded");
  }

  assert.equal((await stops()).size, 1);
  assert.equal((await trip()).revision, 2);
});

test("Simultaneous delivery of the same request applies it once", async () => {
  await request("duplicate");

  const results = await Promise.all([
    processItineraryRequest(db, "alice", "duplicate"),
    processItineraryRequest(db, "alice", "duplicate"),
  ]);

  assert.ok(results.every((result) => result.status === "succeeded"));
  assert.equal((await stops()).size, 1);
  assert.equal((await trip()).revision, 2);
});

test("Competing edits at one revision produce one success and one conflict", async () => {
  await request("alice-edit");
  await request("bob-edit", {
    uid: "bob",
    payload: {
      stop: activity({
        title: "Afternoon walk",
        startMinute: 780,
      }),
    },
  });

  const results = await Promise.all([
    processItineraryRequest(db, "alice", "alice-edit"),
    processItineraryRequest(db, "bob", "bob-edit"),
  ]);

  assert.deepEqual(
    results.map((result) => result.status).sort(),
    ["rejected", "succeeded"],
  );
  assert.match(
    results.find((result) => result.status === "rejected").error,
    /changed while you were editing/,
  );

  assert.equal((await stops()).size, 1);
  assert.equal((await trip()).revision, 2);
});

test("A viewer cannot edit the itinerary", async () => {
  await db.doc(`trips/${TRIP}/members/bob`).update({
    role: "viewer",
  });

  await request("viewer-edit", { uid: "bob" });

  const result = await processItineraryRequest(db, "bob", "viewer-edit");

  assert.equal(result.status, "rejected");
  assert.match(result.error, /permission/);
  assert.equal((await stops()).size, 0);
  assert.equal((await trip()).revision, 1);
});

test("A removed member cannot process an earlier pending edit", async () => {
  await request("removed-edit", { uid: "bob" });

  await db.doc(`trips/${TRIP}`).update({
    memberIds: ["alice"],
  });

  await db.doc(`trips/${TRIP}/members/bob`).delete();

  const result = await processItineraryRequest(db, "bob", "removed-edit");

  assert.equal(result.status, "rejected");
  assert.match(result.error, /permission/);
  assert.equal((await stops()).size, 0);
  assert.equal((await trip()).revision, 1);
});

test("Insufficient travel time rejects the change without advancing revision", async () => {
  await request("first");
  await processItineraryRequest(db, "alice", "first");

  await request("too-close", {
    revision: 2,
    payload: {
      stop: activity({
        activityId: "custom-lunch",
        title: "Lunch",
        startMinute: 614,
      }),
    },
  });

  const result = await processItineraryRequest(db, "alice", "too-close");

  assert.equal(result.status, "rejected");
  assert.match(result.error, /at least 15 minutes/);
  assert.equal((await stops()).size, 1);
  assert.equal((await trip()).revision, 2);
});

test("An exact fifteen-minute custom travel gap is accepted", async () => {
  await request("first");
  await processItineraryRequest(db, "alice", "first");

  await request("exact-gap", {
    revision: 2,
    payload: {
      stop: activity({
        activityId: "custom-lunch",
        title: "Lunch",
        startMinute: 615,
      }),
    },
  });

  const result = await processItineraryRequest(db, "alice", "exact-gap");

  assert.equal(result.status, "succeeded");
  assert.equal((await stops()).size, 2);
  assert.equal((await trip()).revision, 3);
});

test("A closed catalog activity is rejected", async () => {
  await db.doc("activities/closed-museum").set({
    destinationId: "atlanta",
    available: false,
  });

  await request("closed", {
    payload: {
      stop: activity({ activityId: "closed-museum" }),
    },
  });

  const result = await processItineraryRequest(db, "alice", "closed");

  assert.equal(result.status, "rejected");
  assert.match(result.error, /unavailable/);
  assert.equal((await stops()).size, 0);
  assert.equal((await trip()).revision, 1);
});

test("Reordering preserves stop IDs and removal deletes only the selected stop", async () => {
  await request("first");
  await processItineraryRequest(db, "alice", "first");

  const firstId = (await trip()).orderedStopIds[0];

  await request("second", {
    revision: 2,
    payload: {
      stop: activity({
        activityId: "custom-lunch",
        title: "Lunch",
        startMinute: 615,
      }),
    },
  });

  await processItineraryRequest(db, "alice", "second");

  const originalIds = (await trip()).orderedStopIds;
  const reversedIds = [...originalIds].reverse();

  await request("reorder", {
    revision: 3,
    action: "reorder",
    payload: { orderedStopIds: reversedIds },
  });

  assert.equal(
    (await processItineraryRequest(db, "alice", "reorder")).status,
    "succeeded",
  );

  assert.deepEqual((await trip()).orderedStopIds, reversedIds);
  assert.deepEqual(
    (await stops()).docs.map((document) => document.id).sort(),
    [...originalIds].sort(),
  );

  await request("remove", {
    revision: 4,
    action: "remove",
    payload: { stopId: firstId },
  });

  assert.equal(
    (await processItineraryRequest(db, "alice", "remove")).status,
    "succeeded",
  );

  assert.equal((await stops()).size, 1);
  assert.equal(
    (await db.doc(`trips/${TRIP}/stops/${firstId}`).get()).exists,
    false,
  );
  assert.deepEqual(
    (await trip()).orderedStopIds,
    originalIds.filter((id) => id !== firstId),
  );
});