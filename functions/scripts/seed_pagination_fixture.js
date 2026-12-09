const { createHash } = require("node:crypto");
const { initializeApp } = require("firebase-admin/app");
const { getAuth } = require("firebase-admin/auth");
const {
  getFirestore,
  FieldValue,
} = require("firebase-admin/firestore");

const hash = (value) =>
  createHash("sha256").update(value).digest("hex");

async function main() {
  const args = process.argv.slice(2);

  const uid = args.find(
    (value) => value.startsWith("--uid="),
  )?.slice(6);

  if (!uid ||
      !/^[A-Za-z0-9_-]{1,128}$/.test(uid) ||
      args.some(
        (value) => !value.startsWith("--uid=") &&
          !["--apply", "--live"].includes(value),
      )) {
    throw new Error(
      "Use --uid=ACCOUNT_UID with optional --apply and --live.",
    );
  }

  const emulator = Boolean(
    process.env.FIRESTORE_EMULATOR_HOST,
  );

  if (!emulator && !args.includes("--live")) {
    throw new Error(
      "Use an emulator or explicitly select --live.",
    );
  }

  initializeApp({
    projectId: "tropica-guide-58442",
  });

  const db = getFirestore();

  const tripId =
    `pagination_fixture_${hash(uid).slice(0, 16)}`;

  const tripRef = db.doc(`trips/${tripId}`);

  if ((await tripRef.get()).exists) {
    throw new Error(
      "Fixture already exists. Refusing to overwrite it.",
    );
  }

  console.log(
    `Fixture: ${tripId}; 100 stops and 100 packing items.`,
  );

  if (!args.includes("--apply")) {
    console.log("Dry run only. No writes.");
    return;
  }

  if (!emulator) {
    await getAuth().getUser(uid);
  }

  const batch = db.batch();
  const timestamp = FieldValue.serverTimestamp();

  const ids = Array.from(
    { length: 100 },
    (_, index) => `stop_${String(index).padStart(3, "0")}`,
  );

  batch.create(tripRef, {
    schemaVersion: 1,
    fixtureKind: "pagination",
    ownerId: uid,
    memberIds: [uid],
    title: "Pagination verification fixture",
    destinationId: "atlanta",
    timezone: "America/New_York",
    startDate: "2026-12-10",
    endDate: "2026-12-12",
    budgetCents: 0,
    orderedStopIds: ids,
    revision: 1,
    createdAt: timestamp,
    updatedAt: timestamp,
  });

  batch.create(
    tripRef.collection("members").doc(uid),
    {
      role: "owner",
      invitationStatus: "accepted",
      planningPreferences: null,
      joinedAt: timestamp,
    },
  );

  for (let index = 0; index < 100; index++) {
    const suffix =
      String(index + 1).padStart(3, "0");

    batch.create(
      tripRef.collection("stops").doc(ids[index]),
      {
        activityId: `fixture_activity_${suffix}`,
        title: `Fixture stop ${suffix}`,
        date: `2026-12-${10 + Math.floor(index / 34)}`,
        startMinute: 480 + (index % 34) * 16,
        durationMinutes: 1,
        costCents: 0,
        revision: 1,
        createdAt: timestamp,
        updatedAt: timestamp,
      },
    );

    const label = `Fixture item ${suffix}`;

    const nameKey = label.normalize("NFKC")
      .trim()
      .replace(/\s+/g, " ")
      .toLowerCase();

    batch.create(
      tripRef.collection("packingItems")
        .doc(hash(nameKey)),
      {
        label,
        nameKey,
        quantity: 1,
        packed: false,
        assignedTo: null,
        revision: index + 1,
        createdBy: uid,
        createdAt: timestamp,
        updatedAt: timestamp,
      },
    );
  }

  batch.create(
    tripRef.collection("packing").doc("state"),
    {
      revision: 100,
      updatedAt: timestamp,
    },
  );

  await batch.commit();

  console.log(
    "Fixture created. Use Browse all trip records, " +
    "not the eight-stop editor.",
  );
}

main().catch((error) => {
  console.error(error.message);
  process.exitCode = 1;
});