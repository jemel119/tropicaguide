const { FieldValue } = require("firebase-admin/firestore");

function validId(value) {
  return typeof value === "string" &&
    /^[A-Za-z0-9_-]{1,128}$/.test(value);
}

function calendarDate(value) {
  if (typeof value !== "string" ||
      !/^\d{4}-\d{2}-\d{2}$/.test(value) ||
      value.startsWith("0000")) {
    return null;
  }

  const date = new Date(`${value}T00:00:00.000Z`);

  return !Number.isNaN(date.getTime()) &&
    date.toISOString().slice(0, 10) === value
    ? date
    : null;
}

function payloadError(payload) {
  const keys = [
    "title",
    "startDate",
    "endDate",
    "budgetCents",
    "removeStopIds",
  ];

  if (!payload ||
      typeof payload !== "object" ||
      Array.isArray(payload) ||
      Object.keys(payload).length !== keys.length ||
      keys.some((key) => !Object.hasOwn(payload, key))) {
    return "The trip update contains missing or unsupported fields.";
  }

  if (typeof payload.title !== "string" ||
      payload.title.trim().length < 2 ||
      payload.title.trim().length > 80) {
    return "Use 2–80 characters for the trip title.";
  }

  const start = calendarDate(payload.startDate);
  const end = calendarDate(payload.endDate);

  if (!start || !end || end < start) {
    return "Choose valid trip dates in the correct order.";
  }

  if ((end.getTime() - start.getTime()) / 86400000 + 1 > 3) {
    return "The Atlanta pilot supports trips lasting one to three days.";
  }

  if (!Number.isSafeInteger(payload.budgetCents) ||
      payload.budgetCents < 0) {
    return "Enter a valid nonnegative trip budget.";
  }

  if (!Array.isArray(payload.removeStopIds) ||
      payload.removeStopIds.length > 8 ||
      payload.removeStopIds.some((id) => !validId(id)) ||
      new Set(payload.removeStopIds).size !==
        payload.removeStopIds.length) {
    return "The affected activity list is invalid.";
  }

  return null;
}

async function processTripUpdateRequest(db, uid, requestId) {
  const requestRef = db.doc(
    `users/${uid}/tripUpdateRequests/${requestId}`,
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
        request.action !== "update" ||
        !validId(request.tripId) ||
        !Number.isSafeInteger(request.expectedRevision) ||
        request.expectedRevision < 1 ||
        request.expectedRevision >= Number.MAX_SAFE_INTEGER) {
      return reject("This trip update request is invalid.");
    }

    const error = payloadError(request.payload);

    if (error) {
      return reject(error);
    }

    const tripRef = db.doc(`trips/${request.tripId}`);

    const tripSnapshot = await transaction.get(tripRef);
    const memberSnapshot = await transaction.get(
      tripRef.collection("members").doc(uid),
    );
    const stopsSnapshot = await transaction.get(
      tripRef.collection("stops").limit(9),
    );

    const trip = tripSnapshot.data();
    const member = memberSnapshot.data();

    if (!tripSnapshot.exists ||
        !Array.isArray(trip.memberIds) ||
        !trip.memberIds.includes(uid) ||
        member?.invitationStatus !== "accepted" ||
        !["owner", "editor"].includes(member.role)) {
      return reject("You do not have permission to edit this trip.");
    }

    if (trip.revision !== request.expectedRevision) {
      return reject(
        "The trip changed while you were editing. Reload it and try again.",
      );
    }

    const orderedStopIds = trip.orderedStopIds;
    const stops = new Map(
      stopsSnapshot.docs.map((document) => [
        document.id,
        document.data(),
      ]),
    );

    if (!Array.isArray(orderedStopIds) ||
        orderedStopIds.length > 8 ||
        stops.size !== orderedStopIds.length ||
        new Set(orderedStopIds).size !== orderedStopIds.length ||
        orderedStopIds.some(
          (id) => !validId(id) || !stops.has(id),
        )) {
      return reject("The itinerary needs to be reloaded before editing.");
    }

    const affectedStopIds = [];

    for (const [id, stop] of stops) {
      if (!calendarDate(stop.date)) {
        return reject("An existing activity contains an invalid date.");
      }

      if (stop.date < request.payload.startDate ||
          stop.date > request.payload.endDate) {
        affectedStopIds.push(id);
      }
    }

    const approvedRemovals = new Set(request.payload.removeStopIds);

    if (approvedRemovals.size !== affectedStopIds.length ||
        affectedStopIds.some((id) => !approvedRemovals.has(id))) {
      return reject(
        "The date change affects scheduled activities. " +
        "Review and confirm the affected activities before saving.",
      );
    }

    for (const id of affectedStopIds) {
      transaction.delete(tripRef.collection("stops").doc(id));
    }

    const revision = trip.revision + 1;

    transaction.update(tripRef, {
      title: request.payload.title.trim(),
      startDate: request.payload.startDate,
      endDate: request.payload.endDate,
      budgetCents: request.payload.budgetCents,
      orderedStopIds: orderedStopIds.filter(
        (id) => !approvedRemovals.has(id),
      ),
      revision,
      updatedAt: FieldValue.serverTimestamp(),
    });

    transaction.update(requestRef, {
      status: "succeeded",
      resultRevision: revision,
      removedStopIds: affectedStopIds,
      completedAt: FieldValue.serverTimestamp(),
    });

    return {
      status: "succeeded",
      resultRevision: revision,
      removedStopIds: affectedStopIds,
    };
  });
}

module.exports = { processTripUpdateRequest };