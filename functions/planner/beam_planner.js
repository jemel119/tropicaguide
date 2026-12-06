const { performance } = require("node:perf_hooks");

const { validatePlan } = require("./constraints");
const { scorePlan } = require("./scoring");
const { findAppendOptions } = require("./scheduling");
const { buildFixedPlan } = require("./fixed_planner");

function compareText(first, second) {
  return first < second ? -1 : first > second ? 1 : 0;
}

function comparePlans(first, second) {
  return second.metrics.objective - first.metrics.objective ||
    first.metrics.totalCostCents - second.metrics.totalCostCents ||
    first.metrics.travelMinutes - second.metrics.travelMinutes ||
    compareText(first.key, second.key);
}

function buildBeamPlan(
  input,
  {
    now = new Date(),
    beamWidth = 40,
    searchBudgetMs = 2000,
  } = {},
) {
  const startedAt = performance.now();

  if (!Number.isInteger(beamWidth) || beamWidth < 1 || beamWidth > 40 ||
      !Number.isInteger(searchBudgetMs) ||
      searchBudgetMs < 1 || searchBudgetMs > 2000) {
    throw new RangeError(
      "Use a beam width from 1 to 40 and a search budget from 1 to 2000 ms.",
    );
  }

  function noPlan(reasons, partial = false) {
    return {
      method: "beam",
      status: "no-plan",
      searchStatus: partial ? "partial" : "complete",
      alternatives: [],
      reasons: [...new Set(reasons)],
      fallback: "Keep the existing itinerary and continue manual planning.",
      elapsedMs: performance.now() - startedAt,
    };
  }

  if (!input?.trip ||
      !Array.isArray(input.candidates) ||
      input.candidates.length > 12 ||
      !Array.isArray(input.members) ||
      !Array.isArray(input.trip.requiredActivityIds) ||
      !(now instanceof Date) ||
      Number.isNaN(now.getTime())) {
    return noPlan(["The optimizer received incomplete planning input."]);
  }

  const fixed = buildFixedPlan(input, { now });
  const searchStartedAt = performance.now();
  const deadline = searchStartedAt + searchBudgetMs;

  const archive = new Map();
  const byId = new Map(
    input.candidates
      .filter((activity) => activity && typeof activity.id === "string")
      .map((activity) => [activity.id, activity]),
  );

  let timedOut = false;
  let evaluatedPlans = 0;
  let refinementAttempts = 0;

  function withinBudget() {
    if (performance.now() >= deadline) {
      timedOut = true;
      return false;
    }

    return true;
  }

  function scoredPlan(stops, validation, source) {
    const metrics = scorePlan({
      activities: validation.activities,
      members: input.members,
      budgetCents: input.trip.budgetCents,
      availableMinutes: validation.metrics.availableMinutes,
      travelMinutes: validation.metrics.travelMinutes,
    });

    return {
      stops,
      metrics,
      key: JSON.stringify(stops),
      source,
      warnings: [
        ...new Set([
          ...validation.warnings,
          ...metrics.warnings,
        ]),
      ],
    };
  }

  function keep(plan) {
    if (!archive.has(plan.key)) {
      archive.set(plan.key, plan);
    }

    if (archive.size > 40) {
      const retained = [...archive.values()]
        .sort(comparePlans)
        .slice(0, 40);

      archive.clear();

      for (const entry of retained) {
        archive.set(entry.key, entry);
      }
    }
  }

  function recordComplete(stops, source) {
    const validation = validatePlan({ ...input, stops }, now);
    evaluatedPlans += 1;

    if (!validation.feasible) {
      return null;
    }

    const plan = scoredPlan(stops, validation, source);
    keep(plan);

    return plan;
  }

  try {
    if (fixed.status === "feasible") {
      recordComplete(fixed.stops, "fixed-fallback");
    }

    let beam = [{ stops: [], selectedIds: new Set() }];

    for (let depth = 0; depth < 8 && beam.length > 0; depth++) {
      if (!withinBudget()) {
        break;
      }

      const next = new Map();

      for (const state of beam) {
        if (!withinBudget()) {
          break;
        }

        for (const activity of input.candidates) {
          if (!withinBudget()) {
            break;
          }

          if (!activity || state.selectedIds.has(activity.id)) {
            continue;
          }

          const options = findAppendOptions(
            input,
            state.stops,
            activity,
            now,
          );

          for (const option of options) {
            if (!withinBudget()) {
              break;
            }

            const partial = scoredPlan(
              option.stops,
              option.validation,
              "beam",
            );

            const selectedIds = new Set(
              option.stops.map((stop) => stop.activityId),
            );

            const missingRequired = input.trip.requiredActivityIds
              .filter((id) => !selectedIds.has(id))
              .length;

            if (!next.has(partial.key)) {
              next.set(partial.key, {
                ...partial,
                selectedIds,
                missingRequired,
              });
            }

            recordComplete(option.stops, "beam");
          }
        }
      }

      beam = [...next.values()]
        .sort((first, second) =>
          first.missingRequired - second.missingRequired ||
          comparePlans(first, second),
        )
        .slice(0, beamWidth);
    }

    function scheduleOrder(ids) {
      let stops = [];

      for (const id of ids) {
        if (!withinBudget()) {
          return null;
        }

        const activity = byId.get(id);

        if (!activity) {
          return null;
        }

        const options = findAppendOptions(input, stops, activity, now);

        if (options.length === 0) {
          return null;
        }

        stops = options[0].stops;
      }

      return stops;
    }

    function tryOrder(ids, source) {
      if (!withinBudget()) {
        return null;
      }

      refinementAttempts += 1;

      const stops = scheduleOrder(ids);

      return stops === null ? null : recordComplete(stops, source);
    }

    for (let pass = 0; pass < 2 && withinBudget(); pass++) {
      const seeds = [...archive.values()]
        .sort(comparePlans)
        .slice(0, 3);

      let improved = false;

      for (const seed of seeds) {
        if (!withinBudget()) {
          break;
        }

        const ids = seed.stops.map((stop) => stop.activityId);
        const selected = new Set(ids);

        if (ids.length < 8) {
          for (const activity of input.candidates) {
            if (!withinBudget()) {
              break;
            }

            if (!activity || selected.has(activity.id)) {
              continue;
            }

            for (let position = 0; position <= ids.length; position++) {
              if (!withinBudget()) {
                break;
              }

              const proposed = [...ids];
              proposed.splice(position, 0, activity.id);

              const plan = tryOrder(proposed, "insertion");

              if (plan &&
                  plan.metrics.objective > seed.metrics.objective) {
                improved = true;
              }
            }
          }
        }

        for (let first = 0; first < ids.length; first++) {
          if (!withinBudget()) {
            break;
          }

          for (let second = first + 1; second < ids.length; second++) {
            if (!withinBudget()) {
              break;
            }

            const proposed = [...ids];
            [proposed[first], proposed[second]] =
              [proposed[second], proposed[first]];

            const plan = tryOrder(proposed, "swap");

            if (plan &&
                plan.metrics.objective > seed.metrics.objective) {
              improved = true;
            }
          }
        }
      }

      if (!improved) {
        break;
      }
    }
  } catch (error) {
    return noPlan([
      error instanceof Error
        ? error.message
        : "The optimizer could not evaluate the planning input.",
    ], timedOut);
  }

  const ranked = [...archive.values()].sort(comparePlans);

  if (ranked.length === 0) {
    return noPlan([
      "The bounded search did not find a complete feasible itinerary.",
      ...(fixed.status === "no-plan" ? fixed.reasons : []),
      "This result does not prove that every possible itinerary is infeasible.",
    ], timedOut);
  }

  const best = ranked[0];

  const cheapest = [...ranked].sort((first, second) =>
    first.metrics.totalCostCents - second.metrics.totalCostCents ||
    comparePlans(first, second),
  )[0];

  const shortest = [...ranked].sort((first, second) =>
    first.metrics.travelMinutes - second.metrics.travelMinutes ||
    comparePlans(first, second),
  )[0];

  const mostBalanced = [...ranked].sort((first, second) =>
    second.metrics.minimumCoverage - first.metrics.minimumCoverage ||
    first.metrics.coverageGap - second.metrics.coverageGap ||
    comparePlans(first, second),
  )[0];

  const chosen = [];
  const chosenKeys = new Set();

  for (const plan of [best, cheapest, shortest, mostBalanced, ...ranked]) {
    if (!chosenKeys.has(plan.key)) {
      chosenKeys.add(plan.key);
      chosen.push(plan);
    }

    if (chosen.length === 3) {
      break;
    }
  }

  return {
    method: "beam",
    status: "feasible",
    searchStatus: timedOut ? "partial" : "complete",
    alternatives: chosen.map((plan) => ({
      stops: plan.stops,
      metrics: plan.metrics,
      source: plan.source,
      warnings: plan.warnings,
      labels: [
        ...(plan.key === best.key
          ? ["Highest score found"]
          : []),
        ...(plan.metrics.totalCostCents < best.metrics.totalCostCents
          ? ["Cheaper than the highest-scoring plan"]
          : []),
        ...(plan.metrics.travelMinutes < best.metrics.travelMinutes
          ? ["Less travel than the highest-scoring plan"]
          : []),
        ...(plan.metrics.minimumCoverage > best.metrics.minimumCoverage
          ? ["Higher minimum member coverage"]
          : []),
      ],
    })),
    reasons: [
      `Retained up to ${beamWidth} partial plans per search depth.`,
      "Partial-plan ranking prioritized required activities, then objective score.",
      "Insertion and swap refinements rebuilt schedules at their " +
      "earliest feasible append positions.",
      "Every returned alternative passed the full constraint validator.",
      "The search is bounded and does not establish a global optimum.",
      ...(timedOut
        ? ["The search budget expired; results are the best validated plans found."]
        : []),
    ],
    usedFixedFallback: best.source === "fixed-fallback",
    evaluatedPlans,
    refinementAttempts,
    beamWidth,
    searchBudgetMs,
    baselineElapsedMs: searchStartedAt - startedAt,
    searchElapsedMs: performance.now() - searchStartedAt,
    elapsedMs: performance.now() - startedAt,
    fallback: null,
  };
}

module.exports = { buildBeamPlan };