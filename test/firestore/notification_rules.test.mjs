import { readFileSync } from "node:fs";
import { before, after, beforeEach, test } from "node:test";

import {
  initializeTestEnvironment,
  assertSucceeds,
  assertFails,
} from "@firebase/rules-unit-testing";

import {
  doc,
  collection,
  getDoc,
  getDocs,
  setDoc,
  updateDoc,
  deleteDoc,
  serverTimestamp,
  Timestamp,
} from "firebase/firestore";

let environment;

before(async () => {
  environment = await initializeTestEnvironment({
    projectId: "demo-tropicaguide",
    firestore: {
      host: "127.0.0.1",
      port: 8080,
      rules: readFileSync("firestore.rules", "utf8"),
    },
  });
});

beforeEach(async () => {
  await environment.clearFirestore();

  await environment.withSecurityRulesDisabled(async (context) => {
    await setDoc(
      doc(context.firestore(), "users/alice/notifications/notice-one"),
      {
        schemaVersion: 1,
        title: "Itinerary updated",
        body: "Open the trip to review it.",
        destination: "itinerary",
        tripId: "trip-one",
        createdAt: Timestamp.fromMillis(1_790_000_000_000),
        readAt: null,
        sourceType: "itinerary",
        sourceRequestPath: "users/bob/itineraryRequests/change-one",
      },
    );
  });
});

after(async () => {
  await environment?.cleanup();
});

function db(uid) {
  return uid
    ? environment.authenticatedContext(uid).firestore()
    : environment.unauthenticatedContext().firestore();
}

function notice(database) {
  return doc(database, "users/alice/notifications/notice-one");
}

function installation(database, id = "installation-one") {
  return doc(database, "pushInstallations", id);
}

function registration(overrides = {}) {
  return {
    schemaVersion: 1,
    ownerUid: "alice",
    installationId: "installation-one",
    platform: "android",
    enabled: true,
    createdAt: serverTimestamp(),
    updatedAt: serverTimestamp(),
    ...overrides,
  };
}

test("Only the inbox owner can read a notification", async () => {
  await assertSucceeds(getDoc(notice(db("alice"))));
  await assertFails(getDoc(notice(db("bob"))));
  await assertFails(getDoc(notice(db(null))));
});

test("The owner can mark an unread notification read using server time", async () => {
  await assertSucceeds(
    updateDoc(notice(db("alice")), {
      readAt: serverTimestamp(),
    }),
  );
});

test("Clients cannot create or delete inbox notifications", async () => {
  const owner = db("alice");

  await assertFails(
    setDoc(doc(owner, "users/alice/notifications/forged"), {
      schemaVersion: 1,
      title: "Forged notification",
      readAt: null,
      createdAt: serverTimestamp(),
    }),
  );

  await assertFails(deleteDoc(notice(owner)));
});

test("The owner cannot change notification content or its destination", async () => {
  for (const changes of [
    { title: "Changed" },
    { body: "Changed" },
    { destination: "inbox" },
    { tripId: "different-trip" },
    { sourceType: "collaboration" },
  ]) {
    await assertFails(updateDoc(notice(db("alice")), changes));
  }
});

test("Read timestamps cannot be forged reset or rewritten", async () => {
  const target = notice(db("alice"));

  await assertFails(
    updateDoc(target, {
      readAt: Timestamp.fromMillis(1_790_000_000_001),
    }),
  );

  await assertSucceeds(
    updateDoc(target, { readAt: serverTimestamp() }),
  );

  await assertFails(updateDoc(target, { readAt: null }));
  await assertFails(
    updateDoc(target, { readAt: serverTimestamp() }),
  );
});

test("Another account cannot mark the owner's notification read", async () => {
  await assertFails(
    updateDoc(notice(db("bob")), {
      readAt: serverTimestamp(),
    }),
  );
});

test("An owner can register refresh read and remove their installation", async () => {
  const target = installation(db("alice"));

  await assertSucceeds(setDoc(target, registration()));
  await assertSucceeds(getDoc(target));

  await assertSucceeds(
    updateDoc(target, { updatedAt: serverTimestamp() }),
  );

  await assertSucceeds(deleteDoc(target));
});

test("Another account cannot read claim modify or delete an installation", async () => {
  await assertSucceeds(
    setDoc(installation(db("alice")), registration()),
  );

  const outsider = installation(db("bob"));

  await assertFails(getDoc(outsider));

  await assertFails(
    updateDoc(outsider, {
      ownerUid: "bob",
      updatedAt: serverTimestamp(),
    }),
  );

  await assertFails(deleteDoc(outsider));
});

test("Installation ownership cannot be transferred by its current owner", async () => {
  const target = installation(db("alice"));

  await assertSucceeds(setDoc(target, registration()));

  await assertFails(
    updateDoc(target, {
      ownerUid: "bob",
      updatedAt: serverTimestamp(),
    }),
  );
});

test("Invalid installation records are rejected", async () => {
  for (const overrides of [
    { ownerUid: "bob" },
    { installationId: "different-installation" },
    { platform: "unsupported" },
    { enabled: false },
    { unexpected: true },
    { schemaVersion: 2 },
  ]) {
    await assertFails(
      setDoc(installation(db("alice")), registration(overrides)),
    );
  }
});

test("Clients cannot enumerate device registrations", async () => {
  await assertSucceeds(
    setDoc(installation(db("alice")), registration()),
  );

  await assertFails(
    getDocs(collection(db("alice"), "pushInstallations")),
  );
});

test("Unauthenticated clients cannot register or inspect installations", async () => {
  await assertFails(
    setDoc(installation(db(null)), registration()),
  );

  await assertFails(getDoc(installation(db(null))));
});

test("Clients cannot create delivery ledger records", async () => {
  await assertFails(
    setDoc(doc(db("alice"), "notificationDeliveries/forged"), {
      status: "sent",
      ownerUid: "alice",
    }),
  );
});