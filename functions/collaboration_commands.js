const { FieldValue, Timestamp } = require("firebase-admin/firestore");

const MAX_MEMBERS = 4;
const INVITATION_LIFETIME_MS = 7 * 24 * 60 * 60 * 1000;

function validId(value) {
  return typeof value === "string" &&
    /^[A-Za-z0-9_-]{1,128}$/.test(value);
}

function exactKeys(value, keys) {
  return value !== null &&
    typeof value === "object" &&
    !Array.isArray(value) &&
    Object.keys(value).length === keys.length &&
    keys.every((key) => Object.hasOwn(value, key));
}

async function processCollaborationRequest(db, uid, requestId) {
  const requestRef = db.doc(
    `users/${uid}/collaborationRequests/${requestId}`,
  );
  const now = Timestamp.now();

  return db.runTransaction(async (transaction) => {
    const requestSnapshot = await transaction.get(requestRef);

    if (!requestSnapshot.exists) {
      return { status: "missing" };
    }

    const request = requestSnapshot.data();

    if (request.status !== "pending") {
      return { status: request.status };
    }

    function reject(error) {
      transaction.update(requestRef, {
        status: "rejected",
        error,
        completedAt: FieldValue.serverTimestamp(),
      });

      return { status: "rejected", error };
    }

    const actions = ["invite", "accept", "decline", "setRole", "remove"];

    if (request.schemaVersion !== 1 ||
        request.actorUid !== uid ||
        !validId(request.tripId) ||
        !actions.includes(request.action)) {
      return reject("This collaboration request is invalid.");
    }

    const responding = ["accept", "decline"].includes(request.action);
    const payloadKeys = responding
      ? []
      : request.action === "remove"
        ? ["targetUid"]
        : ["targetUid", "role"];

    if (!exactKeys(request.payload, payloadKeys)) {
      return reject("The collaboration details are invalid.");
    }

    const targetUid = responding ? uid : request.payload.targetUid;

    if (!validId(targetUid)) {
      return reject("Enter a valid member account ID.");
    }

    if (!responding &&
        (!Number.isSafeInteger(request.expectedRevision) ||
         request.expectedRevision < 1)) {
      return reject("Reload the trip before managing members.");
    }

    if (responding && request.expectedRevision !== null) {
      return reject("This invitation response is invalid.");
    }

    if (["invite", "setRole"].includes(request.action) &&
        !["editor", "viewer"].includes(request.payload.role)) {
      return reject("Choose either editor or viewer access.");
    }

    const tripRef = db.doc(`trips/${request.tripId}`);
    const actorRef = tripRef.collection("members").doc(uid);
    const targetRef = tripRef.collection("members").doc(targetUid);
    const invitationRef = db.doc(
      `users/${targetUid}/tripInvites/${request.tripId}`,
    );

    const tripSnapshot = await transaction.get(tripRef);
    const actorSnapshot = await transaction.get(actorRef);
    const targetSnapshot = await transaction.get(targetRef);
    const invitationSnapshot = await transaction.get(invitationRef);

    const trip = tripSnapshot.data();
    const actor = actorSnapshot.data();
    const target = targetSnapshot.data();
    const invitation = invitationSnapshot.data();

    if (!tripSnapshot.exists ||
        !Array.isArray(trip.memberIds) ||
        !Number.isSafeInteger(trip.revision) ||
        trip.revision < 1 ||
        trip.revision >= Number.MAX_SAFE_INTEGER) {
      return reject("This trip is unavailable.");
    }

    if (!responding) {
      if (trip.ownerId !== uid ||
          actor?.role !== "owner" ||
          actor?.invitationStatus !== "accepted" ||
          !trip.memberIds.includes(uid)) {
        return reject("Only the trip owner can manage members.");
      }

      if (trip.revision !== request.expectedRevision) {
        return reject(
          "This trip changed. Reload it before managing members.",
        );
      }

      if (targetUid === uid || targetUid === trip.ownerId) {
        return reject("The owner's membership cannot be changed here.");
      }
    }

    let memberIds = [...trip.memberIds];

    if (request.action === "invite") {
      const membersSnapshot = await transaction.get(
        tripRef.collection("members").limit(MAX_MEMBERS + 1),
      );

      if (targetSnapshot.exists || memberIds.includes(targetUid)) {
        return reject("This account already has a membership or invitation.");
      }

      if (membersSnapshot.size >= MAX_MEMBERS) {
        return reject(
          "The pilot supports four people, including pending invitations.",
        );
      }

      const expiresAt = Timestamp.fromMillis(
        now.toMillis() + INVITATION_LIFETIME_MS,
      );

      transaction.create(targetRef, {
        role: request.payload.role,
        invitationStatus: "pending",
        planningPreferences: null,
        invitedBy: uid,
        invitedAt: FieldValue.serverTimestamp(),
        expiresAt,
      });

      transaction.set(invitationRef, {
        tripId: request.tripId,
        tripTitle: trip.title,
        ownerId: uid,
        role: request.payload.role,
        status: "pending",
        invitedAt: FieldValue.serverTimestamp(),
        expiresAt,
      });
    } else if (responding) {
      if (!targetSnapshot.exists ||
          target.invitationStatus !== "pending" ||
          !["editor", "viewer"].includes(target.role) ||
          invitation?.status !== "pending" ||
          invitation.ownerId !== trip.ownerId ||
          invitation.role !== target.role) {
        return reject("This invitation is no longer available.");
      }

      if (request.action === "accept") {
        if (!(target.expiresAt instanceof Timestamp) ||
            target.expiresAt.toMillis() <= now.toMillis() ||
            !(invitation.expiresAt instanceof Timestamp) ||
            invitation.expiresAt.toMillis() <= now.toMillis()) {
          return reject("This invitation has expired. Ask for a new invitation.");
        }

        if (memberIds.includes(uid)) {
          return reject("This account is already a trip member.");
        }

        if (memberIds.length >= MAX_MEMBERS) {
          return reject("This trip has reached its member limit.");
        }

        memberIds.push(uid);

        transaction.update(targetRef, {
          invitationStatus: "accepted",
          joinedAt: FieldValue.serverTimestamp(),
        });

        transaction.update(invitationRef, {
          status: "accepted",
          respondedAt: FieldValue.serverTimestamp(),
        });
      } else {
        transaction.delete(targetRef);

        transaction.update(invitationRef, {
          status: "declined",
          respondedAt: FieldValue.serverTimestamp(),
        });
      }
    } else if (request.action === "setRole") {
      if (!targetSnapshot.exists ||
          target.invitationStatus !== "accepted" ||
          !memberIds.includes(targetUid) ||
          !["editor", "viewer"].includes(target.role)) {
        return reject("Choose an accepted editor or viewer.");
      }

      transaction.update(targetRef, {
        role: request.payload.role,
        updatedAt: FieldValue.serverTimestamp(),
      });

      if (invitationSnapshot.exists) {
        transaction.update(invitationRef, {
          role: request.payload.role,
        });
      }
    } else {
      if (!targetSnapshot.exists ||
          !["pending", "accepted"].includes(target.invitationStatus) ||
          !["editor", "viewer"].includes(target.role)) {
        return reject("This member or invitation no longer exists.");
      }

      memberIds = memberIds.filter((id) => id !== targetUid);

      transaction.delete(targetRef);

      if (invitationSnapshot.exists) {
        transaction.update(invitationRef, {
          status: "revoked",
          revokedAt: FieldValue.serverTimestamp(),
        });
      }
    }

    const revision = trip.revision + 1;

    transaction.update(tripRef, {
      memberIds,
      revision,
      updatedAt: FieldValue.serverTimestamp(),
    });

    transaction.update(requestRef, {
      status: "succeeded",
      resultRevision: revision,
      completedAt: FieldValue.serverTimestamp(),
    });

    return { status: "succeeded", resultRevision: revision };
  });
}

module.exports = { processCollaborationRequest };