const { validatePlan } = require("./constraints");
const { scorePlan } = require("./scoring");
const { findAppendOptions } = require("./scheduling");

function compareText(first, second) {
  return first < second ? -1 : first > second ? 1 : 0;
}

function buildGreedyPlan(input, { now = new Date() } = {}) {
  const selectionSteps = [];

  function noPlan(reasons) {
    return {
      method: "greedy",
      status: "no-plan",
      stops: [],
      metrics: null,
      reasons,
      warnings: [],
      selectionSteps,
      fallback: "Keep the existing itinerary and continue manual planning.",
    };
  }

  if (!input?.trip ||
      !Array.isArray(input.candidates) ||
      input.candidates.length > 12 ||
      !Array.isArray(input.members) ||
      !Array.isArray(input.trip.requiredActivityIds) ||
      !Array.isArray(input.trip.dayWindows) ||
      input.trip.dayWindows.length < 1 ||
      input.trip.dayWindows.length > 3 ||
      !(now instanceof Date) ||
      Number.isNaN(now.getTime())) {
    return noPlan(["The greedy planner received incomplete planning input."]);
  }

  let availableMinutes = 0;

  for (const window of input.trip.dayWindows) {
    if (!window ||
        !Number.isInteger(window.startMinute) ||
        !Number.isInteger(window.endMinute) ||
        window.startMinute < 0 ||
        window.endMinute > 1440 ||
        window.startMinute >= window.endMinute) {
      return noPlan(["A daily planning window is invalid."]);
    }

    availableMinutes += window.endMinute - window.startMinute;
  }

  let currentMetrics;

  try {
    currentMetrics = scorePlan({
      activities: [],
      members: input.members,
      budgetCents: input.trip.budgetCents,
      availableMinutes,
      travelMinutes: 0,
    });
  } catch (error) {
    return noPlan([
      error instanceof Error
        ? error.message
        : "The planning inputs could not be scored.",
    ]);
  }

  let stops = [];
  const selectedIds = new Set();

  while (stops.length < 8) {
    let best = null;

    for (const activity of input.candidates) {
      if (!activity || selectedIds.has(activity.id)) {
        continue;
      }

      const options = findAppendOptions(
        input,
        stops,
        activity,
        now,
      );

      for (const option of options) {
        let metrics;

        try {
          metrics = scorePlan({
            activities: option.validation.activities,
            members: input.members,
            budgetCents: input.trip.budgetCents,
            availableMinutes: option.validation.metrics.availableMinutes,
            travelMinutes: option.validation.metrics.travelMinutes,
          });
        } catch (error) {
          return noPlan([
            error instanceof Error
              ? error.message
              : "A candidate plan could not be scored.",
          ]);
        }

        const preferenceGain =
          metrics.meanCoverage - currentMetrics.meanCoverage;

        const addedTravelMinutes =
          metrics.travelMinutes - currentMetrics.travelMinutes;

        // Zero or reduced travel uses a one-minute denominator.
        // The actual travel change is still reported separately.
        const denominator = Math.max(1, addedTravelMinutes);
        const gainPerTravelMinute = preferenceGain / denominator;
        const scheduleKey = JSON.stringify(option.stops);

        const candidate = {
          activityId: activity.id,
          stops: option.stops,
          metrics,
          preferenceGain,
          addedTravelMinutes,
          gainPerTravelMinute,
          scheduleKey,
        };

        if (best === null ||
            candidate.gainPerTravelMinute > best.gainPerTravelMinute ||
            (
              candidate.gainPerTravelMinute === best.gainPerTravelMinute &&
              (
                compareText(candidate.activityId, best.activityId) < 0 ||
                (
                  candidate.activityId === best.activityId &&
                  compareText(candidate.scheduleKey, best.scheduleKey) < 0
                )
              )
            )) {
          best = candidate;
        }
      }
    }

    if (best === null) {
      break;
    }

    stops = best.stops;
    currentMetrics = best.metrics;
    selectedIds.add(best.activityId);

    selectionSteps.push({
      activityId: best.activityId,
      preferenceGain: best.preferenceGain,
      addedTravelMinutes: best.addedTravelMinutes,
      gainPerTravelMinute: best.gainPerTravelMinute,
    });
  }

  const validation = validatePlan(
    { ...input, stops },
    now,
  );

  if (!validation.feasible) {
    const reasons = [...validation.errors];

    for (const id of input.trip.requiredActivityIds) {
      if (!selectedIds.has(id)) {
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
        : "The completed greedy plan could not be scored.",
    ]);
  }

  return {
    method: "greedy",
    status: "feasible",
    stops,
    metrics,
    reasons: [
      "Each step selected the feasible activity with the highest " +
      "mean preference-coverage gain per added travel minute.",
      "Activity IDs broke ties; schedule order broke ties for the same activity.",
      "Zero or reduced added travel used a one-minute scoring denominator.",
      "The method continued until no activity could be appended " +
      "or the eight-stop limit was reached.",
    ],
    warnings: [
      ...new Set([
        ...validation.warnings,
        ...metrics.warnings,
      ]),
    ],
    selectionSteps,
    fallback: null,
  };
}

module.exports = { buildGreedyPlan };