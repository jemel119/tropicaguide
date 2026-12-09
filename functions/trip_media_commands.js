async function processTripCoverFinalized(db, storage, object) {
  if (!object || typeof object.name !== "string") {
    return { status: "ignored" };
  }

  const match = /^trips\/([A-Za-z0-9_-]{1,128})\/media\/cover$/
    .exec(object.name);

  if (!match) {
    return { status: "ignored" };
  }

  if (typeof object.bucket !== "string" ||
      object.bucket.length === 0 ||
      typeof object.generation !== "string" ||
      !/^[1-9][0-9]*$/.test(object.generation)) {
    throw new Error(
      "The trip cover event is missing its bucket or generation.",
    );
  }

  const tripId = match[1];
  const snapshot = await db.doc(`trips/${tripId}`).get();

  if (snapshot.exists && snapshot.data().status !== "deleting") {
    return {
      status: "retained",
      tripId,
    };
  }

  // Scope deletion to this event's generation. A delayed event must
  // not delete another upload that happens to use the same path.
  await storage.bucket(object.bucket)
    .file(object.name, {
      generation: object.generation,
    })
    .delete({
      ignoreNotFound: true,
    });

  return {
    status: "removed",
    tripId,
    generation: object.generation,
  };
}

module.exports = { processTripCoverFinalized };