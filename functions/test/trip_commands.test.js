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
  processCreateTrip,
} = require("../trip_commands");

const PROJECT = "demo-tropicaguide";

let app;
let db;

before(() => {
  assert.equal(
    process.env.FIRESTORE_EMULATOR_HOST,
    "127.0.0.1:8080",
  );

  app = initializeApp(
    { projectId: PROJECT },
    "trip-tests",
  );

  db = getFirestore(app);
});

beforeEach(async () => {
  const response = await fetch(
    `http://127.0.0.1:8080/emulator/v1/projects/${PROJECT}/databases/(default)/documents`,
    { method: "DELETE" },
  );

  assert.equal(response.ok, true);
});

after(async () => {
  await db.terminate();
  await deleteApp(app);
});

async function request(
  uid = "alice",
  requestId = "request-one",
  payload = {},
) {
  const ref = db.doc(
    `users/${uid}/tripRequests/${requestId}`,
  );

  await ref.set({
    schemaVersion: 1,
    actorUid: uid,
    status: "pending",
    createdAt: FieldValue.serverTimestamp(),
    payload: {
      title: "Atlanta weekend",
      startDate: "2026-12-05",
      endDate: "2026-12-06",
      budgetCents: 15000,
      ...payload,
    },
  });

  return ref;
}

test(
  "A valid request creates a trip and owner membership atomically",
  async () => {
    const ref = await request();

    const result = await processCreateTrip(
      db,
      "alice",
      "request-one",
    );

    assert.equal(result.status, "succeeded");

    const trip = await db.doc(
      `trips/${result.tripId}`,
    ).get();

    const member = await db.doc(
      `trips/${result.tripId}/members/alice`,
    ).get();

    assert.equal(trip.data().ownerId, "alice");
    assert.equal(trip.data().budgetCents, 15000);
    assert.equal(trip.data().revision, 1);
    assert.deepEqual(trip.data().memberIds, ["alice"]);
    assert.equal(member.data().role, "owner");

    assert.equal(
      (await ref.get()).data().tripId,
      result.tripId,
    );
  },
);

test(
  "Repeated and simultaneous processing creates one trip",
  async () => {
    await request();

    const results = await Promise.all([
      processCreateTrip(db, "alice", "request-one"),
      processCreateTrip(db, "alice", "request-one"),
    ]);

    assert.equal(
      results[0].tripId,
      results[1].tripId,
    );

    await processCreateTrip(
      db,
      "alice",
      "request-one",
    );

    assert.equal(
      (await db.collection("trips").get()).size,
      1,
    );
  },
);

test(
  "Reversed and impossible dates create no trip",
  async () => {
    for (const [id, startDate, endDate] of [
      ["reversed", "2026-12-06", "2026-12-05"],
      ["impossible", "2026-02-30", "2026-03-01"],
    ]) {
      await request(
        "alice",
        id,
        { startDate, endDate },
      );

      const result = await processCreateTrip(
        db,
        "alice",
        id,
      );

      assert.equal(result.status, "rejected");
    }

    assert.equal(
      (await db.collection("trips").get()).size,
      0,
    );
  },
);

test(
  "Three days and zero budget are accepted boundaries",
  async () => {
    await request("alice", "boundary", {
      startDate: "2028-02-28",
      endDate: "2028-03-01",
      budgetCents: 0,
    });

    const result = await processCreateTrip(
      db,
      "alice",
      "boundary",
    );

    assert.equal(result.status, "succeeded");
  },
);

test(
  "Oversized trips, bad budgets and extra fields are rejected",
  async () => {
    for (const [id, payload] of [
      ["too-long", { endDate: "2026-12-08" }],
      ["negative", { budgetCents: -1 }],
      ["wrong-type", { budgetCents: "15000" }],
      ["extra", { ownerId: "bob" }],
    ]) {
      await request("alice", id, payload);

      const result = await processCreateTrip(
        db,
        "alice",
        id,
      );

      assert.equal(result.status, "rejected");
    }

    assert.equal(
      (await db.collection("trips").get()).size,
      0,
    );
  },
);

test(
  "Private preferences require explicit consent",
  async () => {
    await db.doc(
      "users/alice/private/preferences",
    ).set({
      interests: ["Culture"],
      dailyBudgetCents: 2500,
      requiresStepFree: true,
      sharePlanningPreferences: false,
    });

    await request();

    const result = await processCreateTrip(
      db,
      "alice",
      "request-one",
    );

    assert.equal(result.status, "succeeded");

    const member = await db.doc(
      `trips/${result.tripId}/members/alice`,
    ).get();

    assert.equal(
      member.data().planningPreferences,
      null,
    );
  },
);

test(
  "Consented preferences remain private instead of being copied into membership",
  async () => {
    const preferencesRef = db.doc(
      "users/alice/private/preferences",
    );

    const preferences = {
      interests: ["Culture"],
      dailyBudgetCents: 2500,
      requiresStepFree: true,
      sharePlanningPreferences: true,
    };

    await preferencesRef.set(preferences);
    await request();

    const result = await processCreateTrip(
      db,
      "alice",
      "request-one",
    );

    assert.equal(result.status, "succeeded");

    const member = await db.doc(
      `trips/${result.tripId}/members/alice`,
    ).get();

    assert.equal(member.exists, true);
    assert.equal(member.data().role, "owner");
    assert.equal(
      member.data().planningPreferences,
      null,
    );

    for (const field of [
      "interests",
      "dailyBudgetCents",
      "requiresStepFree",
      "sharePlanningPreferences",
    ]) {
      assert.equal(
        Object.hasOwn(member.data(), field),
        false,
        `${field} must not be copied into membership`,
      );
    }

    assert.deepEqual(
      (await preferencesRef.get()).data(),
      preferences,
    );
  },
);

test(
  "Matching request IDs from different users create separate trips",
  async () => {
    await request("alice");
    await request("bob");

    const first = await processCreateTrip(
      db,
      "alice",
      "request-one",
    );

    const second = await processCreateTrip(
      db,
      "bob",
      "request-one",
    );

    assert.notEqual(first.tripId, second.tripId);

    assert.equal(
      (await db.collection("trips").get()).size,
      2,
    );
  },
);

test(
  "A forged actor is rejected without creating a trip",
  async () => {
    const ref = await request();

    await ref.update({ actorUid: "bob" });

    const result = await processCreateTrip(
      db,
      "alice",
      "request-one",
    );

    assert.equal(result.status, "rejected");

    assert.equal(
      (await db.collection("trips").get()).size,
      0,
    );
  },
);

test(
  "Composite IDs cannot collide when user and request IDs contain separators",
  async () => {
    await request("alice_bob", "request");
    await request("alice", "bob_request");

    const first = await processCreateTrip(
      db,
      "alice_bob",
      "request",
    );

    const second = await processCreateTrip(
      db,
      "alice",
      "bob_request",
    );

    assert.notEqual(first.tripId, second.tripId);
  },
);