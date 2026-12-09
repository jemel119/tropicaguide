const { createHash } = require("node:crypto");
const { FieldValue } = require("firebase-admin/firestore");

const {
  consentedPlanningPreferences,
} = require("./planning_preferences");

const { buildPlanningInput } = require("./planner/data_adapter");
const { runComparison } = require("./planner/comparison");

const { getAtlantaWeather } = require("./planner/weather_adapter");
const { attachWeather } = require("./planner/weather_policy");

function validId(value) {
  return typeof value === "string" &&
    /^[A-Za-z0-9_-]{1,128}$/.test(value);
}

function canonical(value) {
  if (Array.isArray(value)) {
    return value.map(canonical);
  }

  if (value !== null && typeof value === "object") {
    return Object.fromEntries(
      Object.keys(value)
        .sort()
        .map((key) => [key, canonical(value[key])]),
    );
  }

  return value;
}

function fingerprint(value) {
  return createHash("sha256")
    .update(JSON.stringify(canonical(value)))
    .digest("hex");
}

function requestError(request, uid) {
  if (!request ||
      request.schemaVersion !== 1 ||
      request.actorUid !== uid ||
      request.action !== "generate" ||
      !validId(request.tripId) ||
      !Number.isSafeInteger(request.expectedRevision) ||
      request.expectedRevision < 1) {
    return "This recommendation request is invalid.";
  }

  const payload = request.payload;
  const allowed = [
    "mode",
    "startMinute",
    "endMinute",
    "requiredActivityIds",
    "unavailableActivityIds",
    "costOverridesCents",
  ];

  if (!payload ||
      typeof payload !== "object" ||
      Array.isArray(payload) ||
      payload.mode !== "simulated" ||
      Object.keys(payload).some((key) => !allowed.includes(key))) {
    return "Choose supported, explicitly simulated planning options.";
  }

  return null;
}

async function readPlanningSource(transaction, db, tripId, uid) {
  const tripRef = db.doc(`trips/${tripId}`);
  const tripSnapshot = await transaction.get(tripRef);
  const trip = tripSnapshot.data();

  if (!tripSnapshot.exists ||
      trip.status === "deleting" ||
      !Array.isArray(trip.memberIds) ||
      trip.memberIds.length < 1 ||
      trip.memberIds.length > 4 ||
      trip.memberIds.some((id) => !validId(id)) ||
      new Set(trip.memberIds).size !== trip.memberIds.length ||
      !trip.memberIds.includes(uid)) {
    return { error: "This trip is unavailable to your account." };
  }

  const memberRecords = [];

  for (const memberUid of trip.memberIds) {
    const snapshot = await transaction.get(
      tripRef.collection("members").doc(memberUid),
    );

    if (!snapshot.exists) {
      return { error: "A trip member record is missing." };
    }

    const member = snapshot.data();

    if (member.invitationStatus !== "accepted" ||
        !["owner", "editor", "viewer"].includes(member.role)) {
      return {
        error: "An accepted trip member record is invalid.",
      };
    }

    memberRecords.push({
      ...member,
      uid: memberUid,
    });
  }

  const actor = memberRecords.find((member) => member.uid === uid);

  if (actor?.invitationStatus !== "accepted" ||
      !["owner", "editor"].includes(actor.role)) {
    return {
      error: "Only accepted owners and editors can request recommendations.",
    };
  }

  // Read private preferences only after validating the requesting actor.
  // Membership snapshots are not authoritative for current consent.
  for (const member of memberRecords) {
    const preferencesSnapshot = await transaction.get(
      db.doc(`users/${member.uid}/private/preferences`),
    );

    try {
      member.planningPreferences = consentedPlanningPreferences(
        preferencesSnapshot.data(),
      );
    } catch (error) {
      return {
        error: error instanceof Error
          ? error.message
          : "Current planning preferences could not be validated.",
      };
    }
  }

  const catalogSnapshot = await transaction.get(
    db.collection("activities")
      .where("destinationId", "==", "atlanta")
      .limit(13),
  );

  if (catalogSnapshot.empty || catalogSnapshot.size > 12) {
    return {
      error: "The Atlanta planning catalog must contain one to 12 activities.",
    };
  }

  const catalog = catalogSnapshot.docs
    .map((document) => ({
      ...document.data(),
      id: document.id,
    }))
    .sort((first, second) =>
      first.id < second.id ? -1 : first.id > second.id ? 1 : 0,
    );

  return { trip, catalog, memberRecords };
}

async function rejectPending(db, requestRef, error) {
  return db.runTransaction(async (transaction) => {
    const snapshot = await transaction.get(requestRef);

    if (!snapshot.exists) {
      return { status: "missing" };
    }

    if (snapshot.data().status !== "pending") {
      return { status: snapshot.data().status };
    }

    transaction.update(requestRef, {
      status: "rejected",
      error,
      completedAt: FieldValue.serverTimestamp(),
    });

    return { status: "rejected", error };
  });
}

async function processRecommendationRequest(db, uid, requestId) {
  const requestRef = db.doc(
    `users/${uid}/recommendationRequests/${requestId}`,
  );

  const recommendationId = createHash("sha256")
    .update(JSON.stringify([uid, requestId]))
    .digest("hex");

  const captured = await db.runTransaction(async (transaction) => {
    const snapshot = await transaction.get(requestRef);

    if (!snapshot.exists) {
      return { finished: true, status: "missing" };
    }

    const request = snapshot.data();

    if (request.status !== "pending") {
      return {
        finished: true,
        status: request.status,
        recommendationId: request.recommendationId ?? null,
      };
    }

    function reject(error) {
      transaction.update(requestRef, {
        status: "rejected",
        error,
        completedAt: FieldValue.serverTimestamp(),
      });

      return { finished: true, status: "rejected", error };
    }

    const error = requestError(request, uid);

    if (error) {
      return reject(error);
    }

    const source = await readPlanningSource(
      transaction,
      db,
      request.tripId,
      uid,
    );

    if (source.error) {
      return reject(source.error);
    }

    if (source.trip.revision !== request.expectedRevision) {
      return reject(
        "The trip changed. Reload it before requesting recommendations.",
      );
    }

    return {
      finished: false,
      request,
      source,
    };
  });

  if (captured.finished) {
    return captured;
  }

  const now = new Date();
  let input;
  let comparison;
  let weather;

  try {
    const baseInput = buildPlanningInput({
      ...captured.source,
      options: captured.request.payload,
      now,
    });

    weather = await getAtlantaWeather(
      baseInput.trip.dayWindows.map((window) => window.date),
    );

    input = attachWeather(baseInput, weather);

    comparison = runComparison(input, {
      now,
      beamWidth: 40,
      searchBudgetMs: 2000,
    });
  } catch (error) {
    return rejectPending(
      db,
      requestRef,
      error instanceof Error
        ? error.message
        : "The planning input could not be evaluated.",
    );
  }

  const inputFingerprint = fingerprint(input);
  const recommendationRef = db.doc(
    `trips/${captured.request.tripId}/recommendations/${recommendationId}`,
  );

  return db.runTransaction(async (transaction) => {
    const requestSnapshot = await transaction.get(requestRef);

    if (!requestSnapshot.exists) {
      return { status: "missing" };
    }

    const request = requestSnapshot.data();

    if (request.status !== "pending") {
      return {
        status: request.status,
        recommendationId: request.recommendationId ?? null,
      };
    }

    function reject(error) {
      transaction.update(requestRef, {
        status: "rejected",
        error,
        completedAt: FieldValue.serverTimestamp(),
      });

      return { status: "rejected", error };
    }

    if (fingerprint({
      actorUid: request.actorUid,
      tripId: request.tripId,
      expectedRevision: request.expectedRevision,
      action: request.action,
      payload: request.payload,
    }) !== fingerprint({
      actorUid: captured.request.actorUid,
      tripId: captured.request.tripId,
      expectedRevision: captured.request.expectedRevision,
      action: captured.request.action,
      payload: captured.request.payload,
    })) {
      return reject("The recommendation request changed during processing.");
    }

    const current = await readPlanningSource(
      transaction,
      db,
      request.tripId,
      uid,
    );

    if (current.error) {
      return reject(current.error);
    }

    if (current.trip.revision !== request.expectedRevision) {
      return reject(
        "The trip changed while planning. Reload and request a new comparison.",
      );
    }

    let currentInput;

    try {
      currentInput = attachWeather(
        buildPlanningInput({
          ...current,
          options: request.payload,
          now,
        }),
        weather,
      );
    } catch (_) {
      return reject(
        "Planning information changed. Request a new comparison.",
      );
    }

    if (fingerprint(currentInput) !== inputFingerprint) {
      return reject(
        "Activity or group planning information changed. " +
        "Request a new comparison.",
      );
    }

    const existing = await transaction.get(recommendationRef);

    if (existing.exists) {
      return reject(
        "This request conflicts with an existing recommendation record.",
      );
    }

    // Convert the result to plain JSON before storing it.
    const storedComparison = JSON.parse(JSON.stringify(comparison));

    transaction.create(recommendationRef, {
      schemaVersion: 1,
      createdBy: uid,
      createdFromRequest: requestId,
      inputRevision: request.expectedRevision,
      inputFingerprint,
      inputSnapshot: input,
      comparison: storedComparison,
      status: comparison.status,
      createdAt: FieldValue.serverTimestamp(),
    });

    transaction.update(requestRef, {
      status: "succeeded",
      recommendationId,
      completedAt: FieldValue.serverTimestamp(),
    });

    return {
      status: "succeeded",
      recommendationId,
    };
  });
}

module.exports = {
  processRecommendationRequest,
  readPlanningSource,
  fingerprint,
};