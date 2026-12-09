const { createHash } = require("node:crypto");
const { FieldValue } = require("firebase-admin/firestore");

const MAX_ITEMS = 50;

const TEMPLATES = {
  "travel-preparation": [
    "Confirm transport arrangements",
    "Check accommodation details",
    "Review the trip budget",
    "Check activity opening hours",
    "Share the itinerary with the group",
  ],
  "day-out": [
    "Check the weather",
    "Confirm the meeting point",
    "Review today's activity times",
    "Check transport disruptions",
    "Confirm everyone's responsibilities",
  ],
};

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

function normalizedLabel(value) {
  return value.normalize("NFKC").trim().replace(/\s+/gu, " ");
}

function labelId(value) {
  return createHash("sha256")
    .update(normalizedLabel(value).toLowerCase())
    .digest("hex");
}

function validTemplateItems(items) {
  if (!Array.isArray(items) ||
      items.length < 1 ||
      items.length > MAX_ITEMS) {
    return false;
  }

  const keys = new Set();

  for (const label of items) {
    if (typeof label !== "string" ||
        label.length > 120 ||
        normalizedLabel(label).length < 1 ||
        normalizedLabel(label).length > 120) {
      return false;
    }

    const key = labelId(label);

    if (keys.has(key)) {
      return false;
    }

    keys.add(key);
  }

  return true;
}

async function processChecklistRequest(db, uid, requestId) {
  const requestRef = db.doc(
    `users/${uid}/checklistRequests/${requestId}`,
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
        templateId: request.templateId ?? null,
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

    const payloadKeys = {
      add: ["label"],
      applyTemplate: ["templateId"],
      applyPersonalTemplate: ["templateId", "templateRevision"],
      saveTemplate: ["title"],
      setDone: ["itemId", "done"],
      assign: ["itemId", "assignedTo"],
      remove: ["itemId"],
      reset: [],
      restore: ["resetId"],
    };

    if (request.schemaVersion !== 1 ||
        request.actorUid !== uid ||
        !validId(request.tripId) ||
        !Object.hasOwn(payloadKeys, request.action) ||
        !exactKeys(request.payload, payloadKeys[request.action])) {
      return reject("This checklist request is invalid.");
    }

    const merging = [
      "add",
      "applyTemplate",
      "applyPersonalTemplate",
    ].includes(request.action);

    if ((merging && request.expectedRevision !== null) ||
        (!merging &&
          (!Number.isSafeInteger(request.expectedRevision) ||
           request.expectedRevision < 0))) {
      return reject("The checklist request revision is invalid.");
    }

    let labels = [];

    if (request.action === "add") {
      const label = request.payload.label;

      if (typeof label !== "string" ||
          label.length > 120 ||
          normalizedLabel(label).length < 1 ||
          normalizedLabel(label).length > 120) {
        return reject("Use 1–120 characters for the checklist item.");
      }

      labels = [normalizedLabel(label)];
    }

    if (request.action === "applyTemplate") {
      const templateId = request.payload.templateId;

      if (typeof templateId !== "string" ||
          !Object.hasOwn(TEMPLATES, templateId)) {
        return reject("Choose an available checklist template.");
      }

      labels = TEMPLATES[templateId];
    }

    if (request.action === "applyPersonalTemplate" &&
        (!validId(request.payload.templateId) ||
         !Number.isSafeInteger(request.payload.templateRevision) ||
         request.payload.templateRevision < 1)) {
      return reject("Choose a valid saved template.");
    }

    if (request.action === "saveTemplate" &&
        (typeof request.payload.title !== "string" ||
         request.payload.title.trim().length < 2 ||
         request.payload.title.trim().length > 80)) {
      return reject("Use 2–80 characters for the template title.");
    }

    if (["setDone", "assign", "remove"].includes(request.action) &&
        !validId(request.payload.itemId)) {
      return reject("Choose a valid checklist item.");
    }

    if (request.action === "setDone" &&
        typeof request.payload.done !== "boolean") {
      return reject("Choose a valid completion status.");
    }

    if (request.action === "assign" &&
        request.payload.assignedTo !== null &&
        !validId(request.payload.assignedTo)) {
      return reject("Choose a valid member or leave the item unassigned.");
    }

    if (request.action === "restore" &&
        !validId(request.payload.resetId)) {
      return reject("Choose a valid checklist reset.");
    }

    const tripRef = db.doc(`trips/${request.tripId}`);
    const stateRef = tripRef.collection("checklists").doc("state");

    const tripSnapshot = await transaction.get(tripRef);
    const actorSnapshot = await transaction.get(
      tripRef.collection("members").doc(uid),
    );
    const stateSnapshot = await transaction.get(stateRef);
    const itemsSnapshot = await transaction.get(
      tripRef.collection("checklistItems").limit(MAX_ITEMS + 1),
    );

    const trip = tripSnapshot.data();
    const actor = actorSnapshot.data();
    const state = stateSnapshot.data();

    if (!tripSnapshot.exists ||
        !Array.isArray(trip.memberIds) ||
        !trip.memberIds.includes(uid) ||
        actor?.invitationStatus !== "accepted" ||
        !["owner", "editor"].includes(actor.role)) {
      return reject("You do not have permission to change this checklist.");
    }

    if (itemsSnapshot.size > MAX_ITEMS) {
      return reject("This checklist exceeds its 50-item limit.");
    }

    const currentRevision = stateSnapshot.exists ? state?.revision : 0;

    if (!Number.isSafeInteger(currentRevision) ||
        currentRevision < 0 ||
        currentRevision >= Number.MAX_SAFE_INTEGER) {
      return reject("The checklist contains an invalid revision.");
    }

    const items = new Map(
      itemsSnapshot.docs.map((document) => [
        document.id,
        document.data(),
      ]),
    );

    for (const item of items.values()) {
      if (typeof item.label !== "string" ||
          typeof item.done !== "boolean" ||
          !Number.isSafeInteger(item.revision) ||
          item.revision < 1 ||
          item.revision > currentRevision) {
        return reject("An existing checklist item contains invalid data.");
      }
    }

    const target = items.get(request.payload.itemId);

    if (["setDone", "assign", "remove"].includes(request.action) &&
        (!target || target.revision !== request.expectedRevision)) {
      return reject(
        "This checklist item changed or was removed. Reload before editing.",
      );
    }

    if (["reset", "restore", "saveTemplate"].includes(request.action) &&
        currentRevision !== request.expectedRevision) {
      return reject(
        "The checklist changed. Reload it before continuing.",
      );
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

    if (request.action === "applyPersonalTemplate") {
      const templateSnapshot = await transaction.get(
        db.doc(
          `users/${uid}/checklistTemplates/${request.payload.templateId}`,
        ),
      );

      const template = templateSnapshot.data();

      if (!templateSnapshot.exists ||
          template.schemaVersion !== 1 ||
          template.revision !== request.payload.templateRevision ||
          !validTemplateItems(template.items)) {
        return reject(
          "This saved template changed or is unavailable. Reload templates.",
        );
      }

      labels = template.items.map(normalizedLabel);
    }

    if (request.action === "saveTemplate") {
      const templateLabels = [...items.values()]
        .map((item) => item.label);

      if (!validTemplateItems(templateLabels)) {
        return reject(
          "Save a checklist containing one to 50 valid, distinct tasks.",
        );
      }

      const templateId = createHash("sha256")
        .update(JSON.stringify([uid, requestId]))
        .digest("hex");

      const templateRef = db.doc(
        `users/${uid}/checklistTemplates/${templateId}`,
      );

      const existingTemplate = await transaction.get(templateRef);

      if (existingTemplate.exists) {
        return reject(
          "This request conflicts with an existing saved template.",
        );
      }

      transaction.create(templateRef, {
        schemaVersion: 1,
        title: request.payload.title.trim(),
        items: templateLabels.map(normalizedLabel),
        revision: 1,
        createdAt: FieldValue.serverTimestamp(),
        updatedAt: FieldValue.serverTimestamp(),
      });

      transaction.update(requestRef, {
        status: "succeeded",
        templateId,
        resultRevision: currentRevision,
        addedCount: 0,
        resetId: null,
        completedAt: FieldValue.serverTimestamp(),
      });

      return {
        status: "succeeded",
        templateId,
        resultRevision: currentRevision,
        addedCount: 0,
      };
    }

    let resetRef = null;
    let reset = null;

    if (request.action === "restore") {
      resetRef = tripRef.collection("checklistResets")
        .doc(request.payload.resetId);

      const resetSnapshot = await transaction.get(resetRef);
      reset = resetSnapshot.data();

      if (!resetSnapshot.exists ||
          state?.lastResetId !== request.payload.resetId ||
          reset.restored !== false ||
          reset.resetRevision !== currentRevision ||
          !Array.isArray(reset.items) ||
          reset.items.length !== items.size) {
        return reject(
          "This reset can no longer be restored without replacing newer work.",
        );
      }

      const seen = new Set();

      for (const entry of reset.items) {
        if (!entry ||
            !validId(entry.id) ||
            typeof entry.done !== "boolean" ||
            !items.has(entry.id) ||
            seen.has(entry.id)) {
          return reject("The saved reset contains invalid information.");
        }

        seen.add(entry.id);
      }
    }

    const additions = labels
      .map((label) => ({ id: labelId(label), label }))
      .filter((item) => !items.has(item.id));

    if (merging && items.size + additions.length > MAX_ITEMS) {
      return reject("This change would exceed the 50-item checklist limit.");
    }

    if (request.action === "reset" && items.size === 0) {
      return reject("There are no checklist items to reset.");
    }

    const revision = merging && additions.length === 0
      ? currentRevision
      : currentRevision + 1;

    let lastResetId = state?.lastResetId ?? null;

    if (merging) {
      for (const item of additions) {
        transaction.create(
          tripRef.collection("checklistItems").doc(item.id),
          {
            label: item.label,
            done: false,
            assignedTo: null,
            revision,
            createdBy: uid,
            createdAt: FieldValue.serverTimestamp(),
            updatedAt: FieldValue.serverTimestamp(),
          },
        );
      }
    } else if (request.action === "reset") {
      lastResetId = createHash("sha256")
        .update(JSON.stringify([uid, requestId]))
        .digest("hex");

      transaction.create(
        tripRef.collection("checklistResets").doc(lastResetId),
        {
          resetRevision: revision,
          restored: false,
          items: [...items].map(([id, item]) => ({
            id,
            done: item.done,
          })),
          createdBy: uid,
          createdAt: FieldValue.serverTimestamp(),
        },
      );

      for (const id of items.keys()) {
        transaction.update(
          tripRef.collection("checklistItems").doc(id),
          {
            done: false,
            revision,
            updatedAt: FieldValue.serverTimestamp(),
          },
        );
      }
    } else if (request.action === "restore") {
      for (const entry of reset.items) {
        transaction.update(
          tripRef.collection("checklistItems").doc(entry.id),
          {
            done: entry.done,
            revision,
            updatedAt: FieldValue.serverTimestamp(),
          },
        );
      }

      transaction.update(resetRef, {
        restored: true,
        restoredAt: FieldValue.serverTimestamp(),
      });

      lastResetId = null;
    } else {
      const itemRef = tripRef.collection("checklistItems")
        .doc(request.payload.itemId);

      if (request.action === "remove") {
        transaction.delete(itemRef);
      } else {
        transaction.update(itemRef, {
          ...(request.action === "setDone"
            ? { done: request.payload.done }
            : { assignedTo: request.payload.assignedTo }),
          revision,
          updatedAt: FieldValue.serverTimestamp(),
        });
      }
    }

    if (revision !== currentRevision) {
      transaction.set(stateRef, {
        revision,
        lastResetId,
        updatedAt: FieldValue.serverTimestamp(),
      });
    }

    transaction.update(requestRef, {
      status: "succeeded",
      resultRevision: revision,
      addedCount: merging ? additions.length : 0,
      resetId: request.action === "reset" ? lastResetId : null,
      completedAt: FieldValue.serverTimestamp(),
    });

    return {
      status: "succeeded",
      resultRevision: revision,
      addedCount: merging ? additions.length : 0,
    };
  });
}

module.exports = { processChecklistRequest };