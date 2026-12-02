const { createHash } = require("node:crypto");
const { FieldValue } = require("firebase-admin/firestore");

const MAX_ITEMS = 100;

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

function normalizeLabel(label) {
  return label.normalize("NFKC").trim().replace(/\s+/gu, " ");
}

function itemKey(label) {
  return normalizeLabel(label).toLowerCase();
}

async function processPackingRequest(db, uid, requestId) {
  const requestRef = db.doc(
    `users/${uid}/packingRequests/${requestId}`,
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
        itemId: request.itemId ?? null,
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

    const actions = [
      "add",
      "setPacked",
      "setQuantity",
      "assign",
      "remove",
    ];

    if (request.schemaVersion !== 1 ||
        request.actorUid !== uid ||
        !validId(request.tripId) ||
        !actions.includes(request.action)) {
      return reject("This packing request is invalid.");
    }

    const payloadKeys = {
      add: ["label", "quantity"],
      setPacked: ["itemId", "packed"],
      setQuantity: ["itemId", "quantity"],
      assign: ["itemId", "assignedTo"],
      remove: ["itemId"],
    };

    if (!exactKeys(request.payload, payloadKeys[request.action])) {
      return reject("The packing details are invalid.");
    }

    const adding = request.action === "add";

    if (adding && request.expectedRevision !== null) {
      return reject("This packing request revision is invalid.");
    }

    if (!adding &&
        (!Number.isSafeInteger(request.expectedRevision) ||
         request.expectedRevision < 1)) {
      return reject("Reload this packing item before editing.");
    }

    let label = null;
    let nameKey = null;
    let itemId = request.payload.itemId;

    if (adding) {
      if (typeof request.payload.label !== "string" ||
          request.payload.label.length > 120) {
        return reject("Use 1–120 characters for the item name.");
      }

      label = normalizeLabel(request.payload.label);

      if (label.length < 1 || label.length > 120) {
        return reject("Use 1–120 characters for the item name.");
      }

      nameKey = itemKey(label);
      itemId = createHash("sha256").update(nameKey).digest("hex");
    } else if (!validId(itemId)) {
      return reject("Choose a valid packing item.");
    }

    if (["add", "setQuantity"].includes(request.action) &&
        (!Number.isInteger(request.payload.quantity) ||
         request.payload.quantity < 1 ||
         request.payload.quantity > 999)) {
      return reject("Enter a quantity from 1 to 999.");
    }

    if (request.action === "setPacked" &&
        typeof request.payload.packed !== "boolean") {
      return reject("Choose a valid packed status.");
    }

    if (request.action === "assign" &&
        request.payload.assignedTo !== null &&
        !validId(request.payload.assignedTo)) {
      return reject("Choose a valid member or leave the item unassigned.");
    }

    const tripRef = db.doc(`trips/${request.tripId}`);
    const stateRef = tripRef.collection("packing").doc("state");
    const itemRef = tripRef.collection("packingItems").doc(itemId);

    const tripSnapshot = await transaction.get(tripRef);
    const actorSnapshot = await transaction.get(
      tripRef.collection("members").doc(uid),
    );
    const stateSnapshot = await transaction.get(stateRef);
    const itemSnapshot = await transaction.get(itemRef);

    const trip = tripSnapshot.data();
    const actor = actorSnapshot.data();
    const state = stateSnapshot.data();
    const existing = itemSnapshot.data();

    if (!tripSnapshot.exists ||
        !Array.isArray(trip.memberIds) ||
        !trip.memberIds.includes(uid) ||
        actor?.invitationStatus !== "accepted" ||
        !["owner", "editor"].includes(actor.role)) {
      return reject("You do not have permission to change this packing list.");
    }

    const currentRevision = stateSnapshot.exists ? state?.revision : 0;

    if (!Number.isSafeInteger(currentRevision) ||
        currentRevision < 0 ||
        currentRevision >= Number.MAX_SAFE_INTEGER) {
      return reject("The packing list contains an invalid revision.");
    }

    if (adding && itemSnapshot.exists) {
      if (existing.nameKey !== nameKey) {
        return reject("This item conflicts with an existing packing record.");
      }

      // A separate request for the same normalized name never creates
      // another item or silently increases its quantity.
      transaction.update(requestRef, {
        status: "succeeded",
        itemId,
        duplicate: true,
        resultRevision: currentRevision,
        completedAt: FieldValue.serverTimestamp(),
      });

      return {
        status: "succeeded",
        itemId,
        duplicate: true,
        resultRevision: currentRevision,
      };
    }

    if (!adding &&
        (!itemSnapshot.exists ||
         existing.revision !== request.expectedRevision)) {
      return reject(
        "This packing item changed or was removed. Reload it before editing.",
      );
    }

    if (adding) {
      const itemsSnapshot = await transaction.get(
        tripRef.collection("packingItems").limit(MAX_ITEMS),
      );

      if (itemsSnapshot.size >= MAX_ITEMS) {
        return reject("This packing list has reached its 100-item limit.");
      }
    }

    if (request.action === "assign" &&
        request.payload.assignedTo !== null) {
      const assignedSnapshot = await transaction.get(
        tripRef.collection("members").doc(request.payload.assignedTo),
      );

      if (!trip.memberIds.includes(request.payload.assignedTo) ||
          assignedSnapshot.data()?.invitationStatus !== "accepted") {
        return reject("Assign items only to accepted trip members.");
      }
    }

    const revision = currentRevision + 1;

    if (adding) {
      transaction.create(itemRef, {
        label,
        nameKey,
        quantity: request.payload.quantity,
        packed: false,
        assignedTo: null,
        revision,
        createdBy: uid,
        createdAt: FieldValue.serverTimestamp(),
        updatedAt: FieldValue.serverTimestamp(),
      });
    } else if (request.action === "remove") {
      transaction.delete(itemRef);
    } else {
      const changes = {
        revision,
        updatedAt: FieldValue.serverTimestamp(),
      };

      if (request.action === "setPacked") {
        changes.packed = request.payload.packed;
      } else if (request.action === "setQuantity") {
        changes.quantity = request.payload.quantity;
      } else {
        changes.assignedTo = request.payload.assignedTo;
      }

      transaction.update(itemRef, changes);
    }

    transaction.set(stateRef, {
      revision,
      updatedAt: FieldValue.serverTimestamp(),
    });

    transaction.update(requestRef, {
      status: "succeeded",
      itemId,
      duplicate: false,
      resultRevision: revision,
      completedAt: FieldValue.serverTimestamp(),
    });

    return {
      status: "succeeded",
      itemId,
      duplicate: false,
      resultRevision: revision,
    };
  });
}

module.exports = { processPackingRequest };