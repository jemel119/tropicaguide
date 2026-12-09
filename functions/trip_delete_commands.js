const { FieldValue } = require("firebase-admin/firestore");
const { getStorage } = require("firebase-admin/storage");

function validId(value) {
  return typeof value === "string" &&
    /^[A-Za-z0-9_-]{1,128}$/.test(value);
}

function validRequest(request, uid) {
  return request &&
    request.schemaVersion === 1 &&
    request.actorUid === uid &&
    request.action === "delete" &&
    validId(request.tripId) &&
    Number.isSafeInteger(request.expectedRevision) &&
    request.expectedRevision >= 1 &&
    request.expectedRevision < Number.MAX_SAFE_INTEGER &&
    request.payload &&
    typeof request.payload === "object" &&
    !Array.isArray(request.payload) &&
    Object.keys(request.payload).length === 0;
}

async function deleteInvitations(db, tripId) {
  while (true) {
    const snapshot = await db.collectionGroup("tripInvites")
      .where("tripId", "==", tripId)
      .limit(100)
      .get();

    if (snapshot.empty) {
      return;
    }

    const batch = db.batch();

    for (const document of snapshot.docs) {
      const parts = document.ref.path.split("/");

      if (parts.length !== 4 ||
          parts[0] !== "users" ||
          !validId(parts[1]) ||
          parts[2] !== "tripInvites" ||
          parts[3] !== tripId) {
        throw new Error(
          "An invitation has an unexpected path. Cleanup needs review.",
        );
      }

      batch.delete(document.ref);
    }

    await batch.commit();
  }
}

async function deleteTripCover(tripId, storageBucket) {
  if (!validId(tripId)) {
    throw new Error("The trip image cleanup path is invalid.");
  }

  const bucket = storageBucket ?? getStorage().bucket();

  await bucket.file(`trips/${tripId}/media/cover`).delete({
    ignoreNotFound: true,
  });
}

async function processTripDeleteRequest(
  db,
  uid,
  requestId,
  storageBucket,
) {
  const requestRef = db.doc(
    `users/${uid}/tripDeleteRequests/${requestId}`,
  );

  const preparation = await db.runTransaction(async (transaction) => {
    const requestSnapshot = await transaction.get(requestRef);

    if (!requestSnapshot.exists) {
      return { cleanup: false, status: "missing" };
    }

    const request = requestSnapshot.data();

    if (request.status !== "pending") {
      return {
        cleanup: false,
        status: request.status,
      };
    }

    function reject(error) {
      transaction.update(requestRef, {
        status: "rejected",
        error,
        completedAt: FieldValue.serverTimestamp(),
      });

      return { cleanup: false, status: "rejected", error };
    }

    if (!validRequest(request, uid)) {
      return reject("This trip deletion request is invalid.");
    }

    // The initial authorization was recorded before access was revoked.
    // Retries resume even if the trip document has already been deleted.
    if (request.phase === "cleanup") {
      return {
        cleanup: true,
        tripId: request.tripId,
      };
    }

    if (request.phase !== undefined) {
      return reject("This deletion request has an invalid processing phase.");
    }

    const tripRef = db.doc(`trips/${request.tripId}`);
    const tripSnapshot = await transaction.get(tripRef);
    const membersSnapshot = await transaction.get(
      tripRef.collection("members").limit(5),
    );

    const trip = tripSnapshot.data();
    const owner = membersSnapshot.docs.find(
      (document) => document.id === uid,
    )?.data();

    if (!tripSnapshot.exists ||
        trip.ownerId !== uid ||
        !Array.isArray(trip.memberIds) ||
        !trip.memberIds.includes(uid) ||
        owner?.role !== "owner" ||
        owner?.invitationStatus !== "accepted") {
      return reject("Only the accepted trip owner can delete this trip.");
    }

    if (trip.revision !== request.expectedRevision) {
      return reject(
        "The trip changed. Reload it before confirming deletion.",
      );
    }

    if (membersSnapshot.size > 4 ||
        membersSnapshot.docs.some(
          (document) => !validId(document.id),
        )) {
      return reject("The membership records need review before deletion.");
    }

    for (const member of membersSnapshot.docs) {
      transaction.delete(member.ref);

      transaction.delete(
        db.doc(`users/${member.id}/tripInvites/${request.tripId}`),
      );
    }

    transaction.update(tripRef, {
      memberIds: [],
      status: "deleting",
      deletionRequestId: requestId,
      deletedBy: uid,
      revision: trip.revision + 1,
      updatedAt: FieldValue.serverTimestamp(),
    });

    transaction.update(requestRef, {
      phase: "cleanup",
      resultRevision: trip.revision + 1,
      deletionStartedAt: FieldValue.serverTimestamp(),
    });

    return {
      cleanup: true,
      tripId: request.tripId,
    };
  });

  if (!preparation.cleanup) {
    return preparation;
  }

  // Historical declined or revoked invitations may belong to accounts
  // that no longer have a membership document.
  await deleteInvitations(db, preparation.tripId);

  // Storage cleanup must succeed before the request is marked complete.
  await deleteTripCover(preparation.tripId, storageBucket);

  // Failed cleanup leaves the external request ledger available for retry.
  await db.recursiveDelete(
    db.doc(`trips/${preparation.tripId}`),
  );

  return db.runTransaction(async (transaction) => {
    const snapshot = await transaction.get(requestRef);

    if (!snapshot.exists) {
      throw new Error("The deletion request ledger is missing.");
    }

    const request = snapshot.data();

    if (request.status !== "pending") {
      return { status: request.status };
    }

    if (!validRequest(request, uid) ||
        request.tripId !== preparation.tripId ||
        request.phase !== "cleanup") {
      throw new Error("The deletion request changed during cleanup.");
    }

    transaction.update(requestRef, {
      status: "succeeded",
      phase: "complete",
      completedAt: FieldValue.serverTimestamp(),
    });

    return {
      status: "succeeded",
      tripId: preparation.tripId,
    };
  });
}

module.exports = { processTripDeleteRequest };