const { createHash } = require("node:crypto");
const { FieldValue } = require("firebase-admin/firestore");

const {
  scheduleIssues,
  introducedScheduleError,
} = require("./itinerary_schedule");

const MAX_STOPS = 8;

function validId(value) {
  return typeof value === "string" &&
    /^[A-Za-z0-9_-]{1,128}$/.test(value);
}

function hasExactKeys(value, keys) {
  return value !== null &&
    typeof value === "object" &&
    !Array.isArray(value) &&
    Object.keys(value).length === keys.length &&
    keys.every((key) => Object.hasOwn(value, key));
}

function validDate(value) {
  if (typeof value !== "string" ||
      !/^\d{4}-\d{2}-\d{2}$/.test(value) ||
      value.startsWith("0000")) {
    return false;
  }

  const date = new Date(`${value}T00:00:00.000Z`);

  return !Number.isNaN(date.getTime()) &&
    date.toISOString().slice(0, 10) === value;
}

function validateStop(input, trip) {
  const keys = [
    "activityId",
    "title",
    "date",
    "startMinute",
    "durationMinutes",
    "costCents",
  ];

  if (!hasExactKeys(input, keys)) {
    return "The activity details contain missing or unsupported fields.";
  }

  if (!validId(input.activityId)) {
    return "Choose a valid activity.";
  }

  if (typeof input.title !== "string" ||
      input.title.trim().length < 1 ||
      input.title.length > 120) {
    return "Activity titles must contain 1–120 characters.";
  }

  if (!validDate(input.date) ||
      input.date < trip.startDate ||
      input.date > trip.endDate) {
    return "Choose an activity date within the trip dates.";
  }

  if (!Number.isInteger(input.startMinute) ||
      input.startMinute < 0 ||
      input.startMinute >= 1440) {
    return "Choose a start time between 00:00 and 23:59.";
  }

  if (!Number.isInteger(input.durationMinutes) ||
      input.durationMinutes < 1 ||
      input.startMinute + input.durationMinutes > 1440) {
    return "The activity must finish by midnight.";
  }

  if (!Number.isSafeInteger(input.costCents) ||
      input.costCents < 0) {
    return "Enter a valid nonnegative activity cost.";
  }

  return null;
}

function overlaps(first, second) {
  return first.date === second.date &&
    first.startMinute <
      second.startMinute + second.durationMinutes &&
    second.startMinute <
      first.startMinute + first.durationMinutes;
}

async function processItineraryRequest(db, uid, requestId) {
  const requestRef = db.doc(
    `users/${uid}/itineraryRequests/${requestId}`,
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
        tripId: request.tripId ?? null,
      };
    }

    function reject(message) {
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

    if (request.schemaVersion !== 1 ||
        request.actorUid !== uid ||
        !validId(request.tripId) ||
        !Number.isSafeInteger(request.expectedRevision) ||
        request.expectedRevision < 1 ||
        !["add", "update", "remove", "reorder"]
          .includes(request.action)) {
      return reject("This itinerary request is invalid.");
    }

    const tripRef = db.doc(`trips/${request.tripId}`);

    const tripSnapshot = await transaction.get(tripRef);
    const memberSnapshot = await transaction.get(
      tripRef.collection("members").doc(uid),
    );

    const trip = tripSnapshot.data();
    const member = memberSnapshot.data();

    if (!tripSnapshot.exists ||
        !Array.isArray(trip.memberIds) ||
        !trip.memberIds.includes(uid) ||
        !memberSnapshot.exists ||
        member.invitationStatus !== "accepted" ||
        !["owner", "editor"].includes(member.role)) {
      return reject(
        "You do not have permission to edit this trip.",
      );
    }

    if (!Number.isSafeInteger(trip.revision) ||
        trip.revision >= Number.MAX_SAFE_INTEGER ||
        !Array.isArray(trip.orderedStopIds) ||
        trip.orderedStopIds.length > MAX_STOPS ||
        trip.orderedStopIds.some((id) => !validId(id)) ||
        new Set(trip.orderedStopIds).size !==
          trip.orderedStopIds.length) {
      return reject(
        "The itinerary needs to be reloaded before editing.",
      );
    }

    if (trip.revision !== request.expectedRevision) {
      return reject(
        "This trip changed while you were editing. Reload it and try again.",
      );
    }

    const stopsSnapshot = await transaction.get(
      tripRef.collection("stops").limit(MAX_STOPS + 1),
    );

    const stops = new Map(
      stopsSnapshot.docs.map((document) => [
        document.id,
        document.data(),
      ]),
    );

    if (stops.size !== trip.orderedStopIds.length ||
        trip.orderedStopIds.some((id) => !stops.has(id))) {
      return reject(
        "The itinerary needs to be reloaded before editing.",
      );
    }

    for (const stop of stops.values()) {
      const input = {
        activityId: stop.activityId,
        title: stop.title,
        date: stop.date,
        startMinute: stop.startMinute,
        durationMinutes: stop.durationMinutes,
        costCents: stop.costCents,
      };

      if (validateStop(input, trip) ||
          !Number.isSafeInteger(stop.revision) ||
          stop.revision < 1 ||
          stop.revision >= Number.MAX_SAFE_INTEGER) {
        return reject(
          "An existing activity contains invalid data.",
        );
      }
    }

    let orderedStopIds = [...trip.orderedStopIds];
    let changedStopId = null;
    let stopWrite = null;

    if (request.action === "add" ||
        request.action === "update") {
      const payloadKeys = request.action === "add"
        ? ["stop"]
        : ["stopId", "stop"];

      if (!hasExactKeys(request.payload, payloadKeys)) {
        return reject("The activity request is invalid.");
      }

      const input = request.payload.stop;
      const error = validateStop(input, trip);

      if (error) {
        return reject(error);
      }

      if (request.action === "add") {
        if (stops.size >= MAX_STOPS) {
          return reject(
            "The pilot supports up to eight itinerary activities.",
          );
        }

        changedStopId = createHash("sha256")
          .update(JSON.stringify([uid, requestId]))
          .digest("hex");

        if (stops.has(changedStopId)) {
          return reject(
            "This activity request conflicts with an existing stop.",
          );
        }

        orderedStopIds.push(changedStopId);
      } else {
        changedStopId = request.payload.stopId;

        if (!validId(changedStopId) ||
            !stops.has(changedStopId)) {
          return reject(
            "This activity no longer exists. Reload the trip.",
          );
        }
      }

      for (const [id, existing] of stops) {
        if (id !== changedStopId &&
            overlaps(input, existing)) {
          return reject(
            "This activity overlaps another activity on the same date.",
          );
        }
      }

      stopWrite = {
        activityId: input.activityId,
        title: input.title.trim(),
        date: input.date,
        startMinute: input.startMinute,
        durationMinutes: input.durationMinutes,
        costCents: input.costCents,
        revision: request.action === "add"
          ? 1
          : stops.get(changedStopId).revision + 1,
        updatedAt: FieldValue.serverTimestamp(),
      };
    } else if (request.action === "remove") {
      if (!hasExactKeys(request.payload, ["stopId"]) ||
          !validId(request.payload.stopId) ||
          !stops.has(request.payload.stopId)) {
        return reject(
          "This activity no longer exists. Reload the trip.",
        );
      }

      changedStopId = request.payload.stopId;

      orderedStopIds = orderedStopIds.filter(
        (id) => id !== changedStopId,
      );
    } else {
      if (!hasExactKeys(
        request.payload,
        ["orderedStopIds"],
      )) {
        return reject("The activity order is invalid.");
      }

      const proposed = request.payload.orderedStopIds;

      if (!Array.isArray(proposed) ||
          proposed.length !== stops.size ||
          new Set(proposed).size !== stops.size ||
          proposed.some(
            (id) => !validId(id) || !stops.has(id),
          )) {
        return reject(
          "The new order must include every activity exactly once.",
        );
      }

      orderedStopIds = [...proposed];
    }

    const proposedStops = new Map(stops);

    if (stopWrite) {
      proposedStops.set(changedStopId, stopWrite);
    } else if (request.action === "remove") {
      proposedStops.delete(changedStopId);
    }

    const activityIds = [...new Set([
      ...[...stops.values()].map(
        (stop) => stop.activityId,
      ),
      ...[...proposedStops.values()].map(
        (stop) => stop.activityId,
      ),
    ])];

    const catalog = new Map();

    for (const activityId of activityIds) {
      const activitySnapshot = await transaction.get(
        db.doc(`activities/${activityId}`),
      );

      if (activitySnapshot.exists) {
        catalog.set(
          activityId,
          activitySnapshot.data(),
        );
      }
    }

    if (stopWrite &&
        catalog.has(stopWrite.activityId)) {
      const activity = catalog.get(stopWrite.activityId);

      if (activity.destinationId !== "atlanta" ||
          activity.available !== true) {
        return reject(
          "This catalog activity is unavailable. Choose another activity.",
        );
      }
    }

    const scheduleError = introducedScheduleError(
      stops,
      proposedStops,
      catalog,
    );

    if (scheduleError) {
      return reject(scheduleError);
    }

    const remainingScheduleIssues = scheduleIssues(
      proposedStops,
      catalog,
    );

    // All transaction reads finish before any successful change is written.
    if (stopWrite) {
      const stopRef = tripRef.collection("stops")
        .doc(changedStopId);

      if (request.action === "add") {
        transaction.create(stopRef, {
          ...stopWrite,
          createdAt: FieldValue.serverTimestamp(),
        });
      } else {
        transaction.update(stopRef, stopWrite);
      }
    } else if (request.action === "remove") {
      transaction.delete(
        tripRef.collection("stops").doc(changedStopId),
      );
    }

    const revision = trip.revision + 1;

    transaction.update(tripRef, {
      orderedStopIds,
      revision,
      travelBufferPolicy: "simulated_walking_v1",
      travelBufferWarningCount:
        remainingScheduleIssues.length,
      updatedAt: FieldValue.serverTimestamp(),
    });

    transaction.update(requestRef, {
      status: "succeeded",
      resultRevision: revision,
      completedAt: FieldValue.serverTimestamp(),
    });

    return {
      status: "succeeded",
      tripId: request.tripId,
      resultRevision: revision,
    };
  });
}

module.exports = { processItineraryRequest };