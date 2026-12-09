const { FieldValue } = require("firebase-admin/firestore");

function validId(value) {
  return typeof value === "string" &&
    /^[A-Za-z0-9_-]{1,128}$/.test(value);
}

async function deleteOlderComparisons(db, tripId, revision) {
  if (!validId(tripId) ||
      !Number.isSafeInteger(revision) ||
      revision < 1) {
    throw new Error("The comparison cleanup identifiers are invalid.");
  }

  let deletedCount = 0;

  while (true) {
    const snapshot = await db.collection(
      `trips/${tripId}/recommendations`,
    )
      .where("inputRevision", "<", revision)
      .limit(100)
      .get();

    if (snapshot.empty) {
      return deletedCount;
    }

    const batch = db.batch();

    for (const document of snapshot.docs) {
      batch.delete(document.ref);
    }

    await batch.commit();
    deletedCount += snapshot.size;
  }
}

async function synchronizeTripPreferences(db, tripRef, uid) {
  const result = await db.runTransaction(async (transaction) => {
    const [
      tripSnapshot,
      memberSnapshot,
      preferencesSnapshot,
    ] = await Promise.all([
      transaction.get(tripRef),
      transaction.get(tripRef.collection("members").doc(uid)),
      transaction.get(
        db.doc(`users/${uid}/private/preferences`),
      ),
    ]);

    const trip = tripSnapshot.data();
    const member = memberSnapshot.data();

    if (!tripSnapshot.exists ||
        trip.status === "deleting" ||
        !Array.isArray(trip.memberIds) ||
        !trip.memberIds.includes(uid) ||
        member?.invitationStatus !== "accepted") {
      return { cutoff: null, changed: false };
    }

    if (!Number.isSafeInteger(trip.revision) ||
        trip.revision < 1 ||
        trip.revision >= Number.MAX_SAFE_INTEGER) {
      throw new Error(
        "The trip revision is invalid during privacy cleanup.",
      );
    }

    const profileRevision = preferencesSnapshot.exists
      ? preferencesSnapshot.data().revision
      : 0;

    if (!Number.isSafeInteger(profileRevision) ||
        profileRevision < 0 ||
        (preferencesSnapshot.exists && profileRevision === 0)) {
      throw new Error("The private preference revision is invalid.");
    }

    const states = trip.planningPreferenceState ?? {};

    if (!states ||
        typeof states !== "object" ||
        Array.isArray(states)) {
      throw new Error("The trip preference version map is invalid.");
    }

    const previous = Object.hasOwn(states, uid)
      ? states[uid]
      : null;

    if (previous?.profileRevision === profileRevision &&
        Number.isSafeInteger(previous.invalidatedAtRevision) &&
        previous.invalidatedAtRevision >= 1 &&
        previous.invalidatedAtRevision <= trip.revision &&
        member.planningPreferences == null) {
      return {
        cutoff: previous.invalidatedAtRevision,
        changed: false,
      };
    }

    const revision = trip.revision + 1;

    transaction.update(
      tripRef.collection("members").doc(uid),
      {
        planningPreferences: null,
      },
    );

    transaction.update(tripRef, {
      planningPreferenceState: {
        ...states,
        [uid]: {
          profileRevision,
          invalidatedAtRevision: revision,
        },
      },
      revision,
      updatedAt: FieldValue.serverTimestamp(),
    });

    return {
      cutoff: revision,
      changed: true,
    };
  });

  const deletedCount = result.cutoff === null
    ? 0
    : await deleteOlderComparisons(
      db,
      tripRef.id,
      result.cutoff,
    );

  return {
    changed: result.changed,
    deletedCount,
  };
}

async function processPreferenceChange(db, uid) {
  if (!validId(uid)) {
    throw new Error("The preference account identifier is invalid.");
  }

  let cursor = null;
  let changedTrips = 0;
  let deletedComparisons = 0;

  while (true) {
    let query = db.collection("trips")
      .where("memberIds", "array-contains", uid)
      .limit(25);

    if (cursor) {
      query = query.startAfter(cursor);
    }

    const trips = await query.get();

    if (trips.empty) {
      break;
    }

    for (const trip of trips.docs) {
      const result = await synchronizeTripPreferences(
        db,
        trip.ref,
        uid,
      );

      changedTrips += result.changed ? 1 : 0;
      deletedComparisons += result.deletedCount;
    }

    if (trips.size < 25) {
      break;
    }

    cursor = trips.docs[trips.docs.length - 1];
  }

  return {
    changedTrips,
    deletedComparisons,
  };
}

module.exports = {
  processPreferenceChange,
  deleteOlderComparisons,
};