const { createHash } = require("node:crypto");
const { FieldValue } = require("firebase-admin/firestore");
const { attachWeather } = require("./planner/weather_policy");

const {
  readPlanningSource,
  fingerprint,
} = require("./recommendation_commands");
const { buildPlanningInput } = require("./planner/data_adapter");
const { validatePlan } = require("./planner/constraints");

function validId(value) {
  return typeof value === "string" &&
    /^[A-Za-z0-9_-]{1,128}$/.test(value);
}

function validPayload(payload) {
  return payload &&
    typeof payload === "object" &&
    !Array.isArray(payload) &&
    Object.keys(payload).length === 3 &&
    ["recommendationId", "method", "alternativeIndex"]
      .every((key) => Object.hasOwn(payload, key)) &&
    typeof payload.recommendationId === "string" &&
    /^[a-f0-9]{64}$/.test(payload.recommendationId) &&
    ["fixed", "greedy", "beam"].includes(payload.method) &&
    (
      payload.method === "beam"
        ? Number.isInteger(payload.alternativeIndex) &&
          payload.alternativeIndex >= 0 &&
          payload.alternativeIndex <= 2
        : payload.alternativeIndex === null
    );
}

function selectedStops(comparison, payload) {
  if (!comparison || comparison.status !== "ready") {
    return null;
  }

  if (payload.method === "beam") {
    const result = comparison.methods?.optimizer?.result;
    const alternative = result?.alternatives?.[payload.alternativeIndex];

    return result?.status === "feasible" &&
      Array.isArray(alternative?.stops)
      ? alternative.stops
      : null;
  }

  const result = comparison.methods?.[payload.method]?.result;

  return result?.status === "feasible" && Array.isArray(result.stops)
    ? result.stops
    : null;
}

async function processRecommendationApplyRequest(db, uid, requestId) {
  const requestRef = db.doc(
    `users/${uid}/recommendationApplyRequests/${requestId}`,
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
        resultRevision: request.resultRevision ?? null,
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

    if (request.schemaVersion !== 1 ||
        request.actorUid !== uid ||
        request.action !== "apply" ||
        !validId(request.tripId) ||
        !Number.isSafeInteger(request.expectedRevision) ||
        request.expectedRevision < 1 ||
        request.expectedRevision >= Number.MAX_SAFE_INTEGER ||
        !validPayload(request.payload)) {
      return reject("This recommendation application request is invalid.");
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
        "The trip changed. Generate a new comparison before applying a plan.",
      );
    }

    const tripRef = db.doc(`trips/${request.tripId}`);
    const recommendationRef = tripRef.collection("recommendations")
      .doc(request.payload.recommendationId);

    const recommendationSnapshot = await transaction.get(
      recommendationRef,
    );
    const recommendation = recommendationSnapshot.data();

    if (!recommendationSnapshot.exists ||
        recommendation.schemaVersion !== 1 ||
        recommendation.status !== "ready" ||
        recommendation.inputRevision !== source.trip.revision) {
      return reject("This comparison is unavailable or uses an older trip.");
    }

    const snapshot = recommendation.inputSnapshot;
    const provenance = snapshot?.provenance;
    const dayWindows = snapshot?.trip?.dayWindows;
    const referenceTime = new Date(provenance?.generatedAt);

    if (provenance?.mode !== "simulated" ||
        Number.isNaN(referenceTime.getTime()) ||
        !Array.isArray(dayWindows) ||
        dayWindows.length < 1 ||
        typeof recommendation.inputFingerprint !== "string") {
      return reject("The saved planning snapshot is invalid.");
    }

    const comparisonAge = Date.now() - referenceTime.getTime();

    if (comparisonAge < 0 || comparisonAge >= 30 * 60 * 1000) {
      return reject(
        "This comparison has expired. Generate a new comparison " +
        "before applying a plan.",
      );
    }

    const weatherSnapshot = provenance.weather;

    if (weatherSnapshot?.days?.some(
      (day) => day.status === "available",
    )) {
      const checkedAt = new Date(weatherSnapshot.checkedAt);
      const weatherAge = Date.now() - checkedAt.getTime();

      if (Number.isNaN(checkedAt.getTime()) ||
          weatherAge < 0 ||
          weatherAge >= 30 * 60 * 1000) {
        return reject(
          "The forecast used by this comparison is no longer current. " +
          "Generate a new comparison.",
        );
      }
    }
    
    let currentInput;

    try {
      currentInput = attachWeather(
        buildPlanningInput({
          ...source,
          options: {
            mode: "simulated",
            startMinute: dayWindows[0].startMinute,
            endMinute: dayWindows[0].endMinute,
            requiredActivityIds: snapshot.trip.requiredActivityIds,
            unavailableActivityIds: provenance.unavailableActivityIds,
            costOverridesCents: provenance.costOverridesCents,
          },
          now: referenceTime,
        }),
        provenance.weather,
      );
    } catch (_) {
      return reject(
        "The planning information changed. Generate a new comparison.",
      );
    }

    if (fingerprint(currentInput) !== recommendation.inputFingerprint) {
      return reject(
        "Activity or group information changed. Generate a new comparison.",
      );
    }

    const stops = selectedStops(
      recommendation.comparison,
      request.payload,
    );

    if (!stops) {
      return reject("Choose an available, feasible plan.");
    }

    const validation = validatePlan({
      ...currentInput,
      stops,
    });

    if (!validation.feasible) {
      return reject(
        "The selected plan failed validation: " +
        validation.errors.join(" "),
      );
    }

    const previousSnapshot = await transaction.get(
      tripRef.collection("stops").limit(9),
    );

    const previous = new Map(
      previousSnapshot.docs.map((document) => [
        document.id,
        document.data(),
      ]),
    );

    const orderedIds = source.trip.orderedStopIds;

    if (!Array.isArray(orderedIds) ||
        orderedIds.length > 8 ||
        previous.size !== orderedIds.length ||
        new Set(orderedIds).size !== orderedIds.length ||
        orderedIds.some((id) => !validId(id) || !previous.has(id))) {
      return reject("The existing itinerary needs to be reloaded.");
    }

    const previousByActivity = new Map();

    for (const id of orderedIds) {
      const item = previous.get(id);

      if (!validId(item.activityId) ||
          !Number.isSafeInteger(item.revision) ||
          item.revision < 1 ||
          item.revision >= Number.MAX_SAFE_INTEGER) {
        return reject("An existing itinerary stop contains invalid data.");
      }

      if (!previousByActivity.has(item.activityId)) {
        previousByActivity.set(item.activityId, id);
      }
    }

    const activities = new Map(
      currentInput.candidates.map((activity) => [
        activity.id,
        activity,
      ]),
    );

    const writes = stops.map((stop) => {
      const existingId = previousByActivity.get(stop.activityId);

      const id = existingId ?? createHash("sha256")
        .update(JSON.stringify([
          request.tripId,
          request.payload.recommendationId,
          stop.activityId,
        ]))
        .digest("hex");

      return {
        id,
        existingId,
        stop,
        activity: activities.get(stop.activityId),
      };
    });

    for (const write of writes) {
      if (!write.existingId && previous.has(write.id)) {
        return reject("A generated stop ID conflicts with the itinerary.");
      }
    }

    const retainedIds = new Set(writes.map((write) => write.id));

    for (const id of previous.keys()) {
      if (!retainedIds.has(id)) {
        transaction.delete(tripRef.collection("stops").doc(id));
      }
    }

    for (const write of writes) {
      const ref = tripRef.collection("stops").doc(write.id);

      const data = {
        activityId: write.activity.id,
        title: write.activity.title,
        date: write.stop.date,
        startMinute: write.stop.startMinute,
        durationMinutes: write.activity.durationMinutes,
        costCents: write.activity.estimatedCostCents,
        revision: write.existingId
          ? previous.get(write.existingId).revision + 1
          : 1,
        planningDataMode: "simulated",
        sourceRecommendationId: request.payload.recommendationId,
        updatedAt: FieldValue.serverTimestamp(),
      };

      if (write.existingId) {
        transaction.update(ref, data);
      } else {
        transaction.create(ref, {
          ...data,
          createdAt: FieldValue.serverTimestamp(),
        });
      }
    }

    const revision = source.trip.revision + 1;

    transaction.update(tripRef, {
      orderedStopIds: writes.map((write) => write.id),
      revision,
      updatedAt: FieldValue.serverTimestamp(),
    });

    transaction.update(recommendationRef, {
      appliedBy: uid,
      appliedAt: FieldValue.serverTimestamp(),
      appliedRevision: revision,
    });

    transaction.update(requestRef, {
      status: "succeeded",
      recommendationId: request.payload.recommendationId,
      resultRevision: revision,
      completedAt: FieldValue.serverTimestamp(),
    });

    return {
      status: "succeeded",
      resultRevision: revision,
    };
  });
}

module.exports = { processRecommendationApplyRequest };