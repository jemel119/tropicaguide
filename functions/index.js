const { initializeApp } = require("firebase-admin/app");
const { getFirestore } = require("firebase-admin/firestore");

const {
  onDocumentCreated,
} = require("firebase-functions/v2/firestore");

const {
  processCreateTrip,
} = require("./trip_commands");

initializeApp();

exports.createTrip = onDocumentCreated(
  {
    document: "users/{uid}/tripRequests/{requestId}",
    region: "us-central1",
    maxInstances: 2,
    concurrency: 8,
    memory: "256MiB",
    timeoutSeconds: 60,
    retry: true,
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