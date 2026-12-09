const { initializeApp } = require("firebase-admin/app");
const { getFirestore } = require("firebase-admin/firestore");
const {
  processPreferenceChange,
} = require("../planning_privacy");

async function main() {
  const args = new Set(process.argv.slice(2));
  const allowed = new Set(["--apply", "--live"]);

  if ([...args].some(
    (argument) => !allowed.has(argument),
  )) {
    throw new Error(
      "Supported options are --apply and --live.",
    );
  }

  if (!process.env.FIRESTORE_EMULATOR_HOST &&
      !args.has("--live")) {
    throw new Error(
      "Set FIRESTORE_EMULATOR_HOST or explicitly use --live.",
    );
  }

  initializeApp({
    projectId: "tropica-guide-58442",
  });

  const db = getFirestore();
  const users = new Set();

  let cursor = null;
  let tripCount = 0;
  let legacyCopies = 0;

  while (true) {
    let query = db.collection("trips").limit(25);

    if (cursor) {
      query = query.startAfter(cursor);
    }

    const trips = await query.get();

    if (trips.empty) {
      break;
    }

    for (const trip of trips.docs) {
      tripCount++;

      const ids = trip.data().memberIds;

      if (!Array.isArray(ids) ||
          ids.length > 4 ||
          ids.some(
            (uid) => typeof uid !== "string" ||
              !/^[A-Za-z0-9_-]{1,128}$/.test(uid),
          )) {
        throw new Error(
          "A trip has invalid membership data.",
        );
      }

      for (const uid of ids) {
        users.add(uid);

        const member = await trip.ref
          .collection("members")
          .doc(uid)
          .get();

        if (member.data()?.planningPreferences != null) {
          legacyCopies++;
        }
      }
    }

    if (trips.size < 25) {
      break;
    }

    cursor = trips.docs[trips.docs.length - 1];
  }

  console.log(`Trips scanned: ${tripCount}`);
  console.log(`Accepted account IDs found: ${users.size}`);
  console.log(
    `Legacy preference copies found: ${legacyCopies}`,
  );

  if (!args.has("--apply")) {
    console.log(
      "Dry run only. No records were changed.",
    );
    return;
  }

  let changedTrips = 0;
  let deletedComparisons = 0;

  for (const uid of users) {
    const result = await processPreferenceChange(db, uid);

    changedTrips += result.changedTrips;
    deletedComparisons += result.deletedComparisons;
  }

  console.log(
    `Trip/account synchronizations: ${changedTrips}`,
  );
  console.log(
    `Old comparisons removed: ${deletedComparisons}`,
  );
}

main().catch(() => {
  console.error(
    "Privacy synchronization failed. " +
    "Check configuration and access.",
  );

  process.exitCode = 1;
});