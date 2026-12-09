const { createHash } = require("node:crypto");
const { FieldValue } = require("firebase-admin/firestore");

const SOURCES = {
  collaboration: "collaborationRequests",
  itinerary: "itineraryRequests",
};

function validId(value) {
  return typeof value === "string" &&
    /^[A-Za-z0-9_-]{1,128}$/.test(value);
}

function notificationId(sourcePath, recipientUid) {
  return createHash("sha256")
    .update(`${sourcePath}|${recipientUid}`)
    .digest("hex");
}

function validSource(request, uid, kind) {
  const actions = kind === "collaboration"
    ? ["invite", "accept", "decline", "setRole", "remove"]
    : ["add", "update", "remove", "reorder"];

  return request &&
    request.schemaVersion === 1 &&
    request.actorUid === uid &&
    request.status === "succeeded" &&
    validId(request.tripId) &&
    actions.includes(request.action);
}

function acceptedMember(trip, uid, member) {
  return Array.isArray(trip.memberIds) &&
    trip.memberIds.includes(uid) &&
    member?.invitationStatus === "accepted" &&
    ["owner", "editor", "viewer"].includes(member.role);
}

function recipientPlans(kind, request, trip, members, actorUid) {
  const acceptedOthers = members.docs
    .filter((document) => {
      return document.id !== actorUid &&
        acceptedMember(trip, document.id, document.data());
    })
    .map((document) => document.id);

  if (kind === "itinerary") {
    return acceptedOthers.map((uid) => ({
      uid,
      destination: "itinerary",
      title: "Itinerary updated",
      body: "A shared trip itinerary changed. Open the trip to review it.",
    }));
  }

  const targetUid = request.payload?.targetUid;

  switch (request.action) {
    case "invite":
      return validId(targetUid) ? [{
        uid: targetUid,
        destination: "invitations",
        title: "New trip invitation",
        body: "You have a trip invitation. Open Invitations to review it.",
      }] : [];

    case "accept":
      return acceptedOthers.map((uid) => ({
        uid,
        destination: "itinerary",
        title: "A traveler joined",
        body: "A traveler joined a shared trip. Open the trip to review it.",
      }));

    case "decline":
      return validId(trip.ownerId) && trip.ownerId !== actorUid ? [{
        uid: trip.ownerId,
        destination: "itinerary",
        title: "Invitation declined",
        body: "A trip invitation was declined. Open the trip to review it.",
      }] : [];

    case "setRole": {
      if (!validId(targetUid)) {
        return [];
      }

      const member = members.docs.find(
        (document) => document.id === targetUid,
      )?.data();

      return [{
        uid: targetUid,
        destination: member?.invitationStatus === "pending"
          ? "invitations"
          : "itinerary",
        title: "Trip role updated",
        body: "Your role in a trip changed. Open the update to review it.",
      }];
    }

    case "remove":
      return validId(targetUid) ? [{
        uid: targetUid,
        destination: "inbox",
        title: "Trip access updated",
        body: "Your access to a trip changed. Check your trip list for current access.",
      }] : [];

    default:
      return [];
  }
}

async function writeNotification(
  db,
  requestRef,
  originalRequest,
  kind,
  actorUid,
  plan,
) {
  const tripId = originalRequest.tripId;
  const tripRef = db.doc(`trips/${tripId}`);
  const memberRef = tripRef.collection("members").doc(plan.uid);

  const id = notificationId(requestRef.path, plan.uid);
  const inboxRef = db.doc(`users/${plan.uid}/notifications/${id}`);

  return db.runTransaction(async (transaction) => {
    const reads = [
      transaction.get(requestRef),
      transaction.get(tripRef),
      transaction.get(memberRef),
      transaction.get(inboxRef),
    ];

    if (plan.destination === "invitations") {
      reads.push(
        transaction.get(
          db.doc(`users/${plan.uid}/tripInvites/${tripId}`),
        ),
      );
    }

    const [
      requestSnapshot,
      tripSnapshot,
      memberSnapshot,
      inboxSnapshot,
      invitationSnapshot,
    ] = await Promise.all(reads);

    if (inboxSnapshot.exists) {
      return false;
    }

    const request = requestSnapshot.data();
    const trip = tripSnapshot.data();
    const member = memberSnapshot.data();

    if (!validSource(request, actorUid, kind) ||
        request.tripId !== tripId ||
        request.action !== originalRequest.action ||
        !tripSnapshot.exists ||
        trip.status === "deleting") {
      return false;
    }

    if (plan.destination === "itinerary" &&
        !acceptedMember(trip, plan.uid, member)) {
      return false;
    }

    if (plan.destination === "invitations") {
      if (kind !== "collaboration" ||
          !["invite", "setRole"].includes(request.action) ||
          request.payload?.targetUid !== plan.uid ||
          member?.invitationStatus !== "pending" ||
          invitationSnapshot?.data()?.status !== "pending") {
        return false;
      }
    }

    if (plan.destination === "inbox" &&
        (kind !== "collaboration" ||
         request.action !== "remove" ||
         request.payload?.targetUid !== plan.uid)) {
      return false;
    }

    transaction.create(inboxRef, {
      schemaVersion: 1,
      title: plan.title,
      body: plan.body,
      destination: plan.destination,
      tripId: plan.destination === "itinerary" ? tripId : null,
      createdAt: FieldValue.serverTimestamp(),
      readAt: null,
      sourceType: kind,
      sourceRequestPath: requestRef.path,
    });

    return true;
  });
}

async function processRequestNotifications(db, kind, uid, requestId) {
  const collection = SOURCES[kind];

  if (!collection || !validId(uid) || !validId(requestId)) {
    throw new Error("The notification source identifiers are invalid.");
  }

  const requestRef = db.doc(
    `users/${uid}/${collection}/${requestId}`,
  );

  const requestSnapshot = await requestRef.get();
  const request = requestSnapshot.data();

  if (!validSource(request, uid, kind)) {
    return { status: "ignored", createdCount: 0 };
  }

  const tripRef = db.doc(`trips/${request.tripId}`);
  const tripSnapshot = await tripRef.get();
  const trip = tripSnapshot.data();

  if (!tripSnapshot.exists || trip.status === "deleting") {
    return { status: "ignored", createdCount: 0 };
  }

  const members = await tripRef.collection("members").limit(5).get();

  if (members.size > 4 ||
      members.docs.some((document) => !validId(document.id))) {
    throw new Error("Trip membership needs review before notifying users.");
  }

  const plans = recipientPlans(kind, request, trip, members, uid);
  const uniquePlans = [
    ...new Map(plans.map((plan) => [plan.uid, plan])).values(),
  ];

  const outcomes = await Promise.allSettled(
    uniquePlans.map((plan) => writeNotification(
      db,
      requestRef,
      request,
      kind,
      uid,
      plan,
    )),
  );

  if (outcomes.some((outcome) => outcome.status === "rejected")) {
    throw new Error("Some inbox notifications could not be saved.");
  }

  return {
    status: "completed",
    createdCount: outcomes.filter(
      (outcome) => outcome.status === "fulfilled" && outcome.value,
    ).length,
  };
}

module.exports = { processRequestNotifications };