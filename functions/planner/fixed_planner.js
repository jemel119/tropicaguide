const { validatePlan } = require("./constraints");
const { scorePlan } = require("./scoring");
const { findAppendOptions } = require("./scheduling");

function compareText(first, second) {
  return first < second ? -1 : first > second ? 1 : 0;
}

function activityOrder(first, second) {
  const firstCategory = typeof first?.category === "string"
    ? first.category
    : "";

  const secondCategory = typeof second?.category === "string"
    ? second.category
    : "";

  const firstName = typeof first?.title === "string"
    ? first.title.toLowerCase()
    : String(first?.id ?? "");

  const secondName = typeof second?.title === "string"
    ? second.title.toLowerCase()
    : String(second?.id ?? "");

  return compareText(firstCategory, secondCategory) ||
    compareText(firstName, secondName) ||
    compareText(String(first?.id ?? ""), String(second?.id ?? ""));
}

function buildFixedPlan(input, { now = new Date() } = {}) {
  const skipped = [];

  function noPlan(reasons) {
    return {
      method: "fixed",
      status: "no-plan",
      stops: [],
      metrics: null,
      reasons,
      warnings: [],
      skipped,
      fallback: "Keep the existing itinerary and continue manual planning.",
    };
  }

  if (!input?.trip ||
      !Array.isArray(input.candidates) ||
      input.candidates.length > 12 ||
      !Array.isArray(input.members) ||
      !Array.isArray(input.trip.requiredActivityIds) ||
      !(now instanceof Date) ||
      Number.isNaN(now.getTime())) {
    return noPlan(["The fixed planner received incomplete planning input."]);
  }

  const ordered = [...input.candidates].sort(activityOrder);
  let stops = [];

  for (const activity of ordered) {
    if (stops.length >= 8) {
      skipped.push({
        activityId: activity?.id ?? null,
        reason: "The eight-stop planning limit was reached.",
      });
      continue;
    }

    const options = findAppendOptions(input, stops, activity, now);

    if (options.length === 0) {
      skipped.push({
        activityId: activity?.id ?? null,
        reason:
          "No feasible append position was found under the current " +
          "schedule, budget, access, opening-hour, and travel constraints.",
      });
      continue;
    }

    // Options are ordered by date, then opening time.
    stops = options[0].stops;
  }

  const validation = validatePlan(
    { ...input, stops },
    now,
  );

  if (!validation.feasible) {
    const reasons = [...validation.errors];

    for (const id of input.trip.requiredActivityIds) {
      if (!stops.some((stop) => stop.activityId === id)) {
        reasons.push(`Required activity ${id} was not scheduled.`);
      }
    }

    return noPlan([...new Set(reasons)]);
  }

  let metrics;

  try {
    metrics = scorePlan({
      activities: validation.activities,
      members: input.members,
      budgetCents: input.trip.budgetCents,
      availableMinutes: validation.metrics.availableMinutes,
      travelMinutes: validation.metrics.travelMinutes,
    });
  } catch (error) {
    return noPlan([
      error instanceof Error
        ? error.message
        : "The fixed plan could not be scored.",
    ]);
  }

  return {
    method: "fixed",
    status: "feasible",
    stops,
    metrics,
    reasons: [
      "Activities were considered in fixed category, name, and ID order.",
      "Each selected activity uses its earliest feasible append position.",
    ],
    warnings: [
      ...new Set([
        ...validation.warnings,
        ...metrics.warnings,
      ]),
    ],
    skipped,
    fallback: null,
  };
}

module.exports = { buildFixedPlan };