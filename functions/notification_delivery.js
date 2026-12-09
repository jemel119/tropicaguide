const { createHash, randomUUID } = require("node:crypto");
const {
  FieldValue,
  Timestamp,
} = require("firebase-admin/firestore");

const LEASE_MILLISECONDS = 3 * 60 * 1000;
const MAXIMUM_AGE_MILLISECONDS = 24 * 60 * 60 * 1000;

const INVALID_REGISTRATION_CODES = new Set([
  "messaging/registration-token-not-registered",
  "messaging/invalid-registration-token",
]);

function validId(value) {
  return typeof value === "string" &&
    /^[A-Za-z0-9_-]{1,128}$/.test(value);
}

function hash(value) {
  return createHash("sha256").update(value).digest("hex");
}

function sameTimestamp(first, second) {
  return first instanceof Timestamp &&
    second instanceof Timestamp &&
    first.seconds === second.seconds &&
    first.nanoseconds === second.nanoseconds;
}

function validNotification(data) {
  if (!data ||
      data.schemaVersion !== 1 ||
      typeof data.title !== "string" ||
      data.title.length < 1 ||
      data.title.length > 140 ||
      typeof data.body !== "string" ||
      data.body.length > 500 ||
      !(data.createdAt instanceof Timestamp)) {
    return false;
  }

  if (data.destination === "itinerary") {
    return validId(data.tripId);
  }

  return ["invitations", "inbox"].includes(data.destination) &&
    data.tripId === null;
}

function activeRegistration(data, uid, installationId) {
  return data &&
    data.schemaVersion === 1 &&
    data.ownerUid === uid &&
    data.installationId === installationId &&
    data.platform === "android" &&
    data.enabled === true &&
    data.updatedAt instanceof Timestamp;
}

async function claimDelivery(
  db,
  uid,
  notificationRef,
  installationRef,
  deliveryRef,
) {
  return db.runTransaction(async (transaction) => {
    const [
      notificationSnapshot,
      installationSnapshot,
      deliverySnapshot,
    ] = await Promise.all([
      transaction.get(notificationRef),
      transaction.get(installationRef),
      transaction.get(deliveryRef),
    ]);

    const notification = notificationSnapshot.data();
    const installation = installationSnapshot.data();
    const previous = deliverySnapshot.data();

    if (!validNotification(notification) ||
        !activeRegistration(installation, uid, installationRef.id)) {
      return { status: "skipped" };
    }

    const now = Date.now();
    const age = now - notification.createdAt.toMillis();

    if (age < -60000 || age >= MAXIMUM_AGE_MILLISECONDS) {
      return { status: "expired" };
    }

    if (["sent", "invalid", "skipped"].includes(previous?.status)) {
      return { status: previous.status };
    }

    if (previous?.status === "sending" &&
        previous.leaseUntil instanceof Timestamp &&
        previous.leaseUntil.toMillis() > now) {
      return { status: "busy" };
    }

    const leaseId = randomUUID();

    transaction.set(deliveryRef, {
      ownerUid: uid,
      notificationPath: notificationRef.path,
      installationId: installationRef.id,
      status: "sending",
      leaseId,
      leaseUntil: Timestamp.fromMillis(now + LEASE_MILLISECONDS),
      attemptCount: Number.isSafeInteger(previous?.attemptCount)
        ? previous.attemptCount + 1
        : 1,
      updatedAt: FieldValue.serverTimestamp(),
    });

    return {
      status: "claimed",
      leaseId,
      notification,
      registrationUpdatedAt: installation.updatedAt,
    };
  });
}

async function finishDelivery(db, deliveryRef, leaseId, fields) {
  await db.runTransaction(async (transaction) => {
    const snapshot = await transaction.get(deliveryRef);

    if (!snapshot.exists || snapshot.data().leaseId !== leaseId) {
      return;
    }

    transaction.update(deliveryRef, {
      ...fields,
      updatedAt: FieldValue.serverTimestamp(),
      leaseUntil: Timestamp.fromMillis(0),
    });
  });
}

async function recordFailure(
  db,
  uid,
  installationRef,
  deliveryRef,
  claim,
  code,
  invalid,
) {
  await db.runTransaction(async (transaction) => {
    const [deliverySnapshot, installationSnapshot] = await Promise.all([
      transaction.get(deliveryRef),
      transaction.get(installationRef),
    ]);

    if (!deliverySnapshot.exists ||
        deliverySnapshot.data().leaseId !== claim.leaseId) {
      return;
    }

    const installation = installationSnapshot.data();

    transaction.update(deliveryRef, {
      status: invalid ? "invalid" : "failed",
      errorCode: code,
      updatedAt: FieldValue.serverTimestamp(),
      leaseUntil: Timestamp.fromMillis(0),
    });

    if (invalid &&
        activeRegistration(installation, uid, installationRef.id) &&
        sameTimestamp(
          installation.updatedAt,
          claim.registrationUpdatedAt,
        )) {
      transaction.delete(installationRef);
    }
  });
}

async function sendToInstallation(
  db,
  messaging,
  uid,
  notificationRef,
  installationRef,
) {
  const deliveryRef = db.doc(
    `notificationDeliveries/${
      hash(`${notificationRef.path}|${installationRef.id}`)
    }`,
  );

  const claim = await claimDelivery(
    db,
    uid,
    notificationRef,
    installationRef,
    deliveryRef,
  );

  if (claim.status === "busy") {
    throw new Error("Another notification delivery attempt is still active.");
  }

  if (claim.status !== "claimed") {
    return { status: claim.status };
  }

  try {
    const latestRegistration = await installationRef.get();

    if (!activeRegistration(
      latestRegistration.data(),
      uid,
      installationRef.id,
    )) {
      await finishDelivery(db, deliveryRef, claim.leaseId, {
        status: "skipped",
      });

      return { status: "skipped" };
    }

    const data = {
      destination: claim.notification.destination,
      notificationId: notificationRef.id,
    };

    if (claim.notification.destination === "itinerary") {
      data.tripId = claim.notification.tripId;
    }

    // Keep private trip details out of operating-system notifications.
    const messageId = await messaging.send({
      fid: installationRef.id,
      notification: {
        title: "TropicaGuide update",
        body: "Open TropicaGuide to view your notifications.",
      },
      data,
      android: {
        priority: "high",
        ttl: MAXIMUM_AGE_MILLISECONDS,
        notification: {
          tag: notificationRef.id,
          sound: "default",
        },
      },
    });

    await finishDelivery(db, deliveryRef, claim.leaseId, {
      status: "sent",
      messageId,
      acceptedAt: FieldValue.serverTimestamp(),
    });

    return { status: "sent" };
  } catch (error) {
    const code = typeof error?.code === "string"
      ? error.code.substring(0, 120)
      : "unknown";

    const invalid = INVALID_REGISTRATION_CODES.has(code);

    await recordFailure(
      db,
      uid,
      installationRef,
      deliveryRef,
      claim,
      code,
      invalid,
    );

    if (invalid) {
      return { status: "invalid" };
    }

    throw new Error("Push delivery failed and needs retry.");
  }
}

async function processInboxNotification(
  db,
  messaging,
  uid,
  notificationId,
) {
  if (!validId(uid) || !validId(notificationId)) {
    throw new Error("The inbox notification identifiers are invalid.");
  }

  const notificationRef = db.doc(
    `users/${uid}/notifications/${notificationId}`,
  );

  const snapshot = await notificationRef.get();

  if (!validNotification(snapshot.data())) {
    return { status: "ignored", sentCount: 0 };
  }

  let cursor = null;
  let sentCount = 0;

  while (true) {
    let query = db.collection("pushInstallations")
      .where("ownerUid", "==", uid)
      .limit(25);

    if (cursor) {
      query = query.startAfter(cursor);
    }

    const installations = await query.get();

    if (installations.empty) {
      break;
    }

    const outcomes = await Promise.allSettled(
      installations.docs.map((document) => sendToInstallation(
        db,
        messaging,
        uid,
        notificationRef,
        document.ref,
      )),
    );

    sentCount += outcomes.filter(
      (outcome) => outcome.status === "fulfilled" &&
        outcome.value.status === "sent",
    ).length;

    if (outcomes.some((outcome) => outcome.status === "rejected")) {
      throw new Error("Some notification deliveries need retry.");
    }

    if (installations.size < 25) {
      break;
    }

    cursor = installations.docs[installations.docs.length - 1];
  }

  return {
    status: "completed",
    sentCount,
  };
}

module.exports = { processInboxNotification };