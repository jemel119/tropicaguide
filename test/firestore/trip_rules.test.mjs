import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { createRequire } from "node:module";

import {
  before,
  after,
  beforeEach,
  test,
} from "node:test";

import {
  initializeTestEnvironment,
  assertSucceeds,
  assertFails,
} from "@firebase/rules-unit-testing";

import {
  doc,
  collection,
  query,
  where,
  getDoc,
  getDocs,
  setDoc,
  updateDoc,
  serverTimestamp,
} from "firebase/firestore";

const require = createRequire(
  new URL("../../functions/package.json", import.meta.url),
);

const {
  initializeApp,
  deleteApp,
} = require("firebase-admin/app");

const {
  getFirestore,
} = require("firebase-admin/firestore");

const {
  processCreateTrip,
} = require("./trip_commands");

let environment;
let app;
let admin;

before(async () => {
  assert.equal(
    process.env.FIRESTORE_EMULATOR_HOST,
    "127.0.0.1:8080",
  );

  environment = await initializeTestEnvironment({
    projectId: "demo-tropicaguide",
    firestore: {
      host: "127.0.0.1",
      port: 8080,
      rules: readFileSync("firestore.rules", "utf8"),
    },
  });

  app = initializeApp(
    { projectId: "demo-tropicaguide" },
    "trip-rule-tests",
  );

  admin = getFirestore(app);
});

beforeEach(async () => {
  await environment.clearFirestore();
});

after(async () => {
  await admin.terminate();
  await deleteApp(app);
  await environment.cleanup();
});

function requestData(uid = "alice", payload = {}) {
  return {
    schemaVersion: 1,
    actorUid: uid,
    status: "pending",
    createdAt: serverTimestamp(),
    payload: {
      title: "Atlanta weekend",
      startDate: "2026-12-05",
      endDate: "2026-12-06",
      budgetCents: 15000,
      ...payload,
    },
  };
}

test("An owner can submit a trip request", async () => {
  const db = environment
    .authenticatedContext("alice")
    .firestore();

  const ref = doc(
    db,
    "users/alice/tripRequests/one",
  );

  await assertSucceeds(
    setDoc(ref, requestData()),
  );

  await assertSucceeds(getDoc(ref));
});

test(
  "Outsiders and unauthenticated clients cannot submit for another account",
  async () => {
    for (const context of [
      environment.authenticatedContext("bob"),
      environment.unauthenticatedContext(),
    ]) {
      await assertFails(
        setDoc(
          doc(
            context.firestore(),
            "users/alice/tripRequests/one",
          ),
          requestData(),
        ),
      );
    }
  },
);

test(
  "Clients cannot forge ownership or complete a request themselves",
  async () => {
    const db = environment
      .authenticatedContext("alice")
      .firestore();

    await assertFails(
      setDoc(
        doc(db, "trips/forged"),
        { ownerId: "alice" },
      ),
    );

    await assertFails(
      setDoc(
        doc(db, "trips/forged/members/alice"),
        { role: "owner" },
      ),
    );

    const ref = doc(
      db,
      "users/alice/tripRequests/one",
    );

    await setDoc(ref, requestData());

    await assertFails(
      updateDoc(ref, {
        status: "succeeded",
        tripId: "forged",
      }),
    );
  },
);

test(
  "After server processing only members can read the trip and membership",
  async () => {
    const owner = environment
      .authenticatedContext("alice")
      .firestore();

    await setDoc(
      doc(owner, "users/alice/tripRequests/one"),
      requestData(),
    );

    const result = await processCreateTrip(
      admin,
      "alice",
      "one",
    );

    await assertSucceeds(
      getDoc(doc(owner, "trips", result.tripId)),
    );

    await assertSucceeds(
      getDoc(
        doc(
          owner,
          "trips",
          result.tripId,
          "members",
          "alice",
        ),
      ),
    );

    const outsider = environment
      .authenticatedContext("bob")
      .firestore();

    await assertFails(
      getDoc(doc(outsider, "trips", result.tripId)),
    );

    await assertFails(
      getDoc(
        doc(
          outsider,
          "trips",
          result.tripId,
          "members",
          "alice",
        ),
      ),
    );
  },
);

test(
  "A trip query must be restricted to the signed-in member",
  async () => {
    const db = environment
      .authenticatedContext("alice")
      .firestore();

    await setDoc(
      doc(db, "users/alice/tripRequests/one"),
      requestData(),
    );

    await processCreateTrip(
      admin,
      "alice",
      "one",
    );

    const owned = query(
      collection(db, "trips"),
      where("memberIds", "array-contains", "alice"),
    );

    const result = await assertSucceeds(
      getDocs(owned),
    );

    assert.equal(result.size, 1);

    await assertFails(
      getDocs(collection(db, "trips")),
    );
  },
);

test(
  "Invalid budgets, extra payload fields and forged actors are denied",
  async () => {
    const db = environment
      .authenticatedContext("alice")
      .firestore();

    for (const payload of [
      { budgetCents: -1 },
      { role: "owner" },
    ]) {
      await assertFails(
        setDoc(
          doc(db, "users/alice/tripRequests/one"),
          requestData("alice", payload),
        ),
      );
    }

    await assertFails(
      setDoc(
        doc(db, "users/alice/tripRequests/one"),
        requestData("bob"),
      ),
    );
  },
);