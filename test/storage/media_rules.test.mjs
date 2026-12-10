import { readFileSync } from "node:fs";
import { before, after, beforeEach, test } from "node:test";

import {
  initializeTestEnvironment,
  assertSucceeds,
  assertFails,
} from "@firebase/rules-unit-testing";

import {
  doc,
  setDoc,
  updateDoc,
  deleteDoc,
} from "firebase/firestore";

import {
  ref,
  uploadBytes,
  getBytes,
  deleteObject,
} from "firebase/storage";

const PROJECT = "demo-tropicaguide";
const BUCKET = `gs://${PROJECT}.appspot.com`;
const TRIP = "media-trip";

const image = new Uint8Array([
  0x89, 0x50, 0x4e, 0x47,
  0x0d, 0x0a, 0x1a, 0x0a,
]);

let environment;

function storage(uid) {
  const context = uid
    ? environment.authenticatedContext(uid)
    : environment.unauthenticatedContext();

  return context.storage(BUCKET);
}

function metadata(uid, contentType = "image/png") {
  return {
    contentType,
    customMetadata: {
      ownerUid: uid,
    },
  };
}

function avatar(uid, actor = uid) {
  return ref(storage(actor), `users/${uid}/profile/avatar`);
}

function cover(uid) {
  return ref(storage(uid), `trips/${TRIP}/media/cover`);
}

before(async () => {
  environment = await initializeTestEnvironment({
    projectId: PROJECT,
    firestore: {
      host: "127.0.0.1",
      port: 8080,
      rules: readFileSync("firestore.rules", "utf8"),
    },
    storage: {
      host: "127.0.0.1",
      port: 9199,
      rules: readFileSync("storage.rules", "utf8"),
    },
  });
});

beforeEach(async () => {
  await environment.clearFirestore();

  await environment.withSecurityRulesDisabled(async (context) => {
    const db = context.firestore();

    await setDoc(doc(db, "trips", TRIP), {
      ownerId: "alice",
      memberIds: ["alice", "bob", "carol"],
    });

    for (const [uid, role] of [
      ["alice", "owner"],
      ["bob", "editor"],
      ["carol", "viewer"],
    ]) {
      await setDoc(doc(db, "trips", TRIP, "members", uid), {
        role,
        invitationStatus: "accepted",
      });
    }

    await setDoc(doc(db, "trips", TRIP, "members", "dave"), {
      role: "editor",
      invitationStatus: "pending",
    });

    const adminStorage = context.storage(BUCKET);

    await uploadBytes(
      ref(adminStorage, "users/alice/profile/avatar"),
      image,
      metadata("alice"),
    );

    await uploadBytes(
      ref(adminStorage, `trips/${TRIP}/media/cover`),
      image,
      metadata("alice"),
    );
  });
});

after(async () => {
  await environment?.cleanup();
});

test("A profile owner can read upload and delete their avatar", async () => {
  await assertSucceeds(getBytes(avatar("alice")));

  await assertSucceeds(
    uploadBytes(avatar("alice"), image, metadata("alice")),
  );

  await assertSucceeds(deleteObject(avatar("alice")));
});

test("Another account cannot read overwrite or delete an avatar", async () => {
  const target = avatar("alice", "bob");

  await assertFails(getBytes(target));

  await assertFails(
    uploadBytes(target, image, metadata("bob")),
  );

  await assertFails(deleteObject(target));
});

test("Unauthenticated clients cannot access profile or trip images", async () => {
  const profile = ref(
    storage(null),
    "users/alice/profile/avatar",
  );

  await assertFails(getBytes(profile));
  await assertFails(getBytes(cover(null)));

  await assertFails(
    uploadBytes(profile, image, metadata("alice")),
  );

  await assertFails(deleteObject(cover(null)));
});

test("Accepted owners and editors can change a trip cover", async () => {
  for (const uid of ["alice", "bob"]) {
    await assertSucceeds(getBytes(cover(uid)));

    await assertSucceeds(
      uploadBytes(cover(uid), image, metadata(uid)),
    );
  }

  await assertSucceeds(deleteObject(cover("bob")));
});

test("An accepted viewer can read but cannot change a trip cover", async () => {
  await assertSucceeds(getBytes(cover("carol")));

  await assertFails(
    uploadBytes(cover("carol"), image, metadata("carol")),
  );

  await assertFails(deleteObject(cover("carol")));
});

test("Pending members and outsiders cannot access a trip cover", async () => {
  for (const uid of ["dave", "outsider"]) {
    await assertFails(getBytes(cover(uid)));

    await assertFails(
      uploadBytes(cover(uid), image, metadata(uid)),
    );

    await assertFails(deleteObject(cover(uid)));
  }
});

test("Removing membership revokes subsequent cover access", async () => {
  await assertSucceeds(getBytes(cover("bob")));

  await environment.withSecurityRulesDisabled(async (context) => {
    const db = context.firestore();

    await updateDoc(doc(db, "trips", TRIP), {
      memberIds: ["alice", "carol"],
    });

    await deleteDoc(doc(db, "trips", TRIP, "members", "bob"));
  });

  await assertFails(getBytes(cover("bob")));

  await assertFails(
    uploadBytes(cover("bob"), image, metadata("bob")),
  );
});

test("Uploads reject unsupported types empty files and forged owner metadata", async () => {
  await assertFails(
    uploadBytes(
      avatar("alice"),
      image,
      metadata("alice", "text/plain"),
    ),
  );

  await assertFails(
    uploadBytes(
      avatar("alice"),
      new Uint8Array(0),
      metadata("alice"),
    ),
  );

  await assertFails(
    uploadBytes(
      avatar("alice"),
      image,
      metadata("bob"),
    ),
  );

  await assertFails(
    uploadBytes(
      avatar("alice"),
      image,
      { contentType: "image/png" },
    ),
  );
});

test("Files larger than five MiB are rejected", async () => {
  await assertFails(
    uploadBytes(
      avatar("alice"),
      new Uint8Array(5 * 1024 * 1024 + 1),
      metadata("alice"),
    ),
  );
});

test("Unrecognized Storage paths remain blocked", async () => {
  await assertFails(
    uploadBytes(
      ref(storage("alice"), "unprotected/example.png"),
      image,
      metadata("alice"),
    ),
  );
});