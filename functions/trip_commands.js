const { createHash } = require("node:crypto");
const { FieldValue } = require("firebase-admin/firestore");

const INTERESTS = [
  "Food",
  "Culture",
  "Nature",
  "Shopping",
  "Entertainment",
];

function calendarDate(value) {
  if (
    typeof value !== "string" ||
    !/^\d{4}-\d{2}-\d{2}$/.test(value)
  ) {
    return null;
  }

  const date = new Date(value + "T00:00:00.000Z");

  return Number.isNaN(date.getTime()) ||
    date.toISOString().slice(0, 10) !== value
    ? null
    : date;
}

function requestError(data, uid) {
  if (
    !data ||
    data.actorUid !== uid ||
    data.schemaVersion !== 1
  ) {
    return "This trip request is invalid.";
  }

  const input = data.payload;

  if (
    !input ||
    typeof input !== "object" ||
    Array.isArray(input)
  ) {
    return "Enter the trip details.";
  }

  const keys = [
    "title",
    "startDate",
    "endDate",
    "budgetCents",
  ];

  if (
    Object.keys(input).length !== keys.length ||
    keys.some((key) => !Object.hasOwn(input, key))
  ) {
    return "The trip details contain unsupported fields.";
  }

  if (
    typeof input.title !== "string" ||
    input.title.trim().length < 2 ||
    input.title.trim().length > 80
  ) {
    return "Use 2 to 80 characters for the trip title.";
  }

  const start = calendarDate(input.startDate);
  const end = calendarDate(input.endDate);

  if (!start || !end || end < start) {
    return "Choose valid start and end dates in the correct order.";
  }

  const days =
    (end.getTime() - start.getTime()) / 86400000 + 1;

  if (days > 3) {
    return "The Atlanta pilot supports trips lasting 1 to 3 days.";
  }

  if (
    !Number.isSafeInteger(input.budgetCents) ||
    input.budgetCents < 0
  ) {
    return "Enter a non-negative trip budget in cents.";
  }

  return null;
}

function sharedPreferences(data) {
  if (!data || data.sharePlanningPreferences !== true) {
    return null;
  }

  const valid =
    Array.isArray(data.interests) &&
    data.interests.every((value) => INTERESTS.includes(value)) &&
    typeof data.requiresStepFree === "boolean" &&
    (
      data.dailyBudgetCents === null ||
      (
        Number.isSafeInteger(data.dailyBudgetCents) &&
        data.dailyBudgetCents >= 0
      )
    );

  if (!valid) {
    return null;
  }

  return {
    interests: [...new Set(data.interests)],
    dailyBudgetCents: data.dailyBudgetCents,
    requiresStepFree: data.requiresStepFree,
  };
}

async function processCreateTrip(db, uid, requestId) {
  const requestRef = db.doc(
    `users/${uid}/tripRequests/${requestId}`,
  );

  const tripId = createHash("sha256")
    .update(JSON.stringify([uid, requestId]))
    .digest("hex");

  const tripRef = db.doc(`trips/${tripId}`);

  return db.runTransaction(async (transaction) => {
    const snapshot = await transaction.get(requestRef);

    if (!snapshot.exists) {
      return { status: "missing" };
    }

    const request = snapshot.data();

    if (request.status !== "pending") {
      return {
        status: request.status,
        tripId: request.tripId ?? null,
      };
    }

    const error = requestError(request, uid);

    if (error) {
      transaction.update(requestRef, {
        status: "rejected",
        error,
        completedAt: FieldValue.serverTimestamp(),
      });

      return { status: "rejected", error };
    }

    const existingTrip = await transaction.get(tripRef);

    const preferences = await transaction.get(
      db.doc(`users/${uid}/private/preferences`),
    );

    if (existingTrip.exists) {
      const message =
        "This request conflicts with an existing trip.";

      transaction.update(requestRef, {
        status: "rejected",
        error: message,
        completedAt: FieldValue.serverTimestamp(),
      });

      return {
        status: "rejected",
        error: message,
      };
    }

    transaction.create(tripRef, {
      schemaVersion: 1,
      ownerId: uid,
      memberIds: [uid],
      title: request.payload.title.trim(),
      destinationId: "atlanta",
      timezone: "America/New_York",
      startDate: request.payload.startDate,
      endDate: request.payload.endDate,
      budgetCents: request.payload.budgetCents,
      orderedStopIds: [],
      revision: 1,
      createdFromRequest: requestId,
      createdAt: FieldValue.serverTimestamp(),
      updatedAt: FieldValue.serverTimestamp(),
    });

    transaction.create(
      tripRef.collection("members").doc(uid),
      {
        role: "owner",
        invitationStatus: "accepted",
        planningPreferences: sharedPreferences(
          preferences.data(),
        ),
        joinedAt: FieldValue.serverTimestamp(),
      },
    );

    transaction.update(requestRef, {
      status: "succeeded",
      tripId,
      completedAt: FieldValue.serverTimestamp(),
    });

    return {
      status: "succeeded",
      tripId,
    };
  });
}

module.exports = { processCreateTrip };