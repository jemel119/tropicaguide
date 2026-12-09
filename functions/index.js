const { initializeApp } = require("firebase-admin/app");
const { getFirestore } = require("firebase-admin/firestore");
const { getMessaging } = require("firebase-admin/messaging");
const { getStorage } = require("firebase-admin/storage");

const {
  onDocumentCreated,
  onDocumentUpdated,
  onDocumentWritten,
} = require("firebase-functions/v2/firestore");

const {
  onObjectFinalized,
} = require("firebase-functions/v2/storage");

const {
  processCreateTrip,
} = require("./trip_commands");

const {
  processTripUpdateRequest,
} = require("./trip_update_commands");

const {
  processTripDeleteRequest,
} = require("./trip_delete_commands");

const {
  processTripCoverFinalized,
} = require("./trip_media_commands");

const {
  processItineraryRequest,
} = require("./itinerary_commands");

const {
  processCollaborationRequest,
} = require("./collaboration_commands");

const {
  processPackingRequest,
} = require("./packing_commands");

const {
  processChecklistRequest,
} = require("./checklist_commands");

const {
  processRecommendationRequest,
} = require("./recommendation_commands");

const {
  processRecommendationApplyRequest,
} = require("./recommendation_apply_commands");

const {
  processRequestNotifications,
} = require("./notification_commands");

const {
  processInboxNotification,
} = require("./notification_delivery");

const {
  processPreferenceChange,
  deleteOlderComparisons,
} = require("./planning_privacy");

initializeApp();

const options = {
  region: "us-central1",
  maxInstances: 2,
  concurrency: 8,
  memory: "256MiB",
  timeoutSeconds: 60,
  retry: true,
};

function becameSuccessful(change) {
  if (!change) {
    return false;
  }

  return change.before.data()?.status !== "succeeded" &&
    change.after.data()?.status === "succeeded";
}

exports.createTrip = onDocumentCreated(
  {
    ...options,
    document: "users/{uid}/tripRequests/{requestId}",
  },
  async (event) => {
    if (!event.data) {
      return;
    }

    await processCreateTrip(
      getFirestore(),
      event.params.uid,
      event.params.requestId,
    );
  },
);

exports.updateTrip = onDocumentCreated(
  {
    ...options,
    document: "users/{uid}/tripUpdateRequests/{requestId}",
  },
  async (event) => {
    if (!event.data) {
      return;
    }

    await processTripUpdateRequest(
      getFirestore(),
      event.params.uid,
      event.params.requestId,
    );
  },
);

exports.deleteTrip = onDocumentCreated(
  {
    ...options,
    document: "users/{uid}/tripDeleteRequests/{requestId}",
    concurrency: 1,
    memory: "512MiB",
    timeoutSeconds: 540,
  },
  async (event) => {
    if (!event.data) {
      return;
    }

    await processTripDeleteRequest(
      getFirestore(),
      event.params.uid,
      event.params.requestId,
    );
  },
);

exports.cleanupTripCover = onObjectFinalized(
  {
    ...options,
  },
  async (event) => {
    if (!event.data) {
      return;
    }

    await processTripCoverFinalized(
      getFirestore(),
      getStorage(),
      event.data,
    );
  },
);

exports.updateItinerary = onDocumentCreated(
  {
    ...options,
    document: "users/{uid}/itineraryRequests/{requestId}",
  },
  async (event) => {
    if (!event.data) {
      return;
    }

    await processItineraryRequest(
      getFirestore(),
      event.params.uid,
      event.params.requestId,
    );
  },
);

exports.manageCollaboration = onDocumentCreated(
  {
    ...options,
    document: "users/{uid}/collaborationRequests/{requestId}",
  },
  async (event) => {
    if (!event.data) {
      return;
    }

    await processCollaborationRequest(
      getFirestore(),
      event.params.uid,
      event.params.requestId,
    );
  },
);

exports.updatePacking = onDocumentCreated(
  {
    ...options,
    document: "users/{uid}/packingRequests/{requestId}",
  },
  async (event) => {
    if (!event.data) {
      return;
    }

    await processPackingRequest(
      getFirestore(),
      event.params.uid,
      event.params.requestId,
    );
  },
);

exports.updateChecklist = onDocumentCreated(
  {
    ...options,
    document: "users/{uid}/checklistRequests/{requestId}",
  },
  async (event) => {
    if (!event.data) {
      return;
    }

    await processChecklistRequest(
      getFirestore(),
      event.params.uid,
      event.params.requestId,
    );
  },
);

exports.generateRecommendations = onDocumentCreated(
  {
    ...options,
    document: "users/{uid}/recommendationRequests/{requestId}",
  },
  async (event) => {
    if (!event.data) {
      return;
    }

    await processRecommendationRequest(
      getFirestore(),
      event.params.uid,
      event.params.requestId,
    );
  },
);

exports.applyRecommendation = onDocumentCreated(
  {
    ...options,
    document: "users/{uid}/recommendationApplyRequests/{requestId}",
  },
  async (event) => {
    if (!event.data) {
      return;
    }

    await processRecommendationApplyRequest(
      getFirestore(),
      event.params.uid,
      event.params.requestId,
    );
  },
);

exports.notifyCollaboration = onDocumentUpdated(
  {
    ...options,
    document: "users/{uid}/collaborationRequests/{requestId}",
  },
  async (event) => {
    if (!becameSuccessful(event.data)) {
      return;
    }

    await processRequestNotifications(
      getFirestore(),
      "collaboration",
      event.params.uid,
      event.params.requestId,
    );
  },
);

exports.notifyItinerary = onDocumentUpdated(
  {
    ...options,
    document: "users/{uid}/itineraryRequests/{requestId}",
  },
  async (event) => {
    if (!becameSuccessful(event.data)) {
      return;
    }

    await processRequestNotifications(
      getFirestore(),
      "itinerary",
      event.params.uid,
      event.params.requestId,
    );
  },
);

exports.deliverInboxNotification = onDocumentCreated(
  {
    ...options,
    document: "users/{uid}/notifications/{notificationId}",
    timeoutSeconds: 120,
  },
  async (event) => {
    if (!event.data) {
      return;
    }

    await processInboxNotification(
      getFirestore(),
      getMessaging(),
      event.params.uid,
      event.params.notificationId,
    );
  },
);

exports.synchronizePlanningPrivacy = onDocumentWritten(
  {
    ...options,
    document: "users/{uid}/private/preferences",
    timeoutSeconds: 540,
    concurrency: 1,
  },
  async (event) => {
    if (!event.data) {
      return;
    }

    await processPreferenceChange(
      getFirestore(),
      event.params.uid,
    );
  },
);

exports.cleanupRemovedMemberComparisons = onDocumentUpdated(
  {
    ...options,
    document: "trips/{tripId}",
    timeoutSeconds: 540,
    concurrency: 1,
  },
  async (event) => {
    if (!event.data) {
      return;
    }

    const before = event.data.before.data();
    const after = event.data.after.data();

    if (after?.status === "deleting" ||
        !Array.isArray(before?.memberIds) ||
        !Array.isArray(after?.memberIds) ||
        !before.memberIds.some(
          (uid) => !after.memberIds.includes(uid),
        )) {
      return;
    }

    await deleteOlderComparisons(
      getFirestore(),
      event.params.tripId,
      after.revision,
    );
  },
);