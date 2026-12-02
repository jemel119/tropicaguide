const {
  initializeApp,
  applicationDefault,
  deleteApp,
} = require("firebase-admin/app");
const { getFirestore, Timestamp } = require("firebase-admin/firestore");

const activities = require("../../data/atlanta_activities.json");

const LIVE_PROJECT = "tropica-guide-58442";
const DEMO_PROJECT = "demo-tropicaguide";
const MAX_ACTIVITIES = 12;

function validateActivity(activity) {
  if (!activity ||
      !/^[A-Za-z0-9_-]{1,128}$/.test(activity.id) ||
      typeof activity.title !== "string" ||
      activity.title.trim().length < 1 ||
      activity.title.length > 120 ||
      typeof activity.description !== "string" ||
      activity.description.trim().length < 1 ||
      activity.description.length > 2000 ||
      activity.destinationId !== "atlanta" ||
      !["Food", "Culture", "Nature", "Shopping", "Entertainment"]
        .includes(activity.category) ||
      !Number.isFinite(activity.latitude) ||
      activity.latitude < -90 ||
      activity.latitude > 90 ||
      !Number.isFinite(activity.longitude) ||
      activity.longitude < -180 ||
      activity.longitude > 180 ||
      !Number.isSafeInteger(activity.estimatedCostCents) ||
      activity.estimatedCostCents < 0 ||
      !Number.isInteger(activity.durationMinutes) ||
      activity.durationMinutes < 1 ||
      activity.durationMinutes > 1440 ||
      (activity.stepFree !== null &&
        typeof activity.stepFree !== "boolean") ||
      typeof activity.available !== "boolean") {
    throw new Error("The catalog contains an invalid activity.");
  }

  const verifiedAt = new Date(activity.verifiedAt);

  if (typeof activity.verifiedAt !== "string" ||
      Number.isNaN(verifiedAt.getTime()) ||
      verifiedAt.toISOString() !== activity.verifiedAt ||
      verifiedAt.getTime() > Date.now()) {
    throw new Error(`Invalid verification date: ${activity.id}`);
  }

  let source;

  try {
    source = new URL(activity.sourceUrl);
  } catch (_) {
    throw new Error(`Invalid source URL: ${activity.id}`);
  }

  if (source.protocol !== "https:" ||
      source.username ||
      source.password) {
    throw new Error(`Invalid source URL: ${activity.id}`);
  }
}

async function main() {
  const args = process.argv.slice(2);
  const live = args.includes("--live");

  if (args.some((arg) => !["--live", "--apply"].includes(arg))) {
    throw new Error("Supported options: --live --apply");
  }

  if (!Array.isArray(activities) ||
      activities.length < 1 ||
      activities.length > MAX_ACTIVITIES) {
    throw new Error("The catalog must contain 1–12 activities.");
  }

  activities.forEach(validateActivity);

  if (new Set(activities.map((activity) => activity.id)).size !==
      activities.length) {
    throw new Error("The catalog contains duplicate activity IDs.");
  }

  const emulatorHost = process.env.FIRESTORE_EMULATOR_HOST;

  if (live && emulatorHost) {
    throw new Error(
      "Remove FIRESTORE_EMULATOR_HOST before selecting the live project.",
    );
  }

  if (live && !args.includes("--apply")) {
    throw new Error("Live loading requires both --live and --apply.");
  }

  if (!live &&
      !["127.0.0.1:8080", "localhost:8080"].includes(emulatorHost)) {
    throw new Error(
      "Start the local Firestore emulator on port 8080 and set " +
      "FIRESTORE_EMULATOR_HOST, or explicitly select --live --apply.",
    );
  }

  const projectId = live ? LIVE_PROJECT : DEMO_PROJECT;

  const app = initializeApp(
    live
      ? { projectId, credential: applicationDefault() }
      : { projectId },
  );

  try {
    const db = getFirestore(app);

    const result = await db.runTransaction(async (transaction) => {
      const existing = await transaction.get(
        db.collection("activities")
          .where("destinationId", "==", "atlanta")
          .limit(MAX_ACTIVITIES + 1),
      );

      if (existing.size > MAX_ACTIVITIES) {
        throw new Error("The existing catalog exceeds the pilot limit.");
      }

      const snapshots = [];

      for (const activity of activities) {
        const ref = db.collection("activities").doc(activity.id);
        snapshots.push(await transaction.get(ref));
      }

      const missing = activities.filter(
        (_, index) => !snapshots[index].exists,
      );

      if (existing.size + missing.length > MAX_ACTIVITIES) {
        throw new Error("Loading these records would exceed 12 activities.");
      }

      for (const activity of missing) {
        const { id, verifiedAt, ...data } = activity;

        transaction.create(db.collection("activities").doc(id), {
          ...data,
          verifiedAt: Timestamp.fromDate(new Date(verifiedAt)),
        });
      }

      return {
        created: missing.length,
        preserved: activities.length - missing.length,
      };
    });

    console.log(`Project: ${projectId}`);
    console.log(`Created: ${result.created}`);
    console.log(`Existing records preserved: ${result.preserved}`);
  } finally {
    await deleteApp(app);
  }
}

main().catch((error) => {
  console.error(error.message);
  process.exitCode = 1;
});