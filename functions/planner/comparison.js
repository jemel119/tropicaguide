const { createHash } = require("node:crypto");
const { performance } = require("node:perf_hooks");

const { validatePlan } = require("./constraints");
const { scorePlan } = require("./scoring");
const { buildFixedPlan } = require("./fixed_planner");
const { buildGreedyPlan } = require("./greedy_planner");
const { buildBeamPlan } = require("./beam_planner");

function canonical(value) {
  if (Array.isArray(value)) {
    return value.map(canonical);
  }

  if (value !== null && typeof value === "object") {
    return Object.fromEntries(
      Object.keys(value)
        .sort()
        .map((key) => [key, canonical(value[key])]),
    );
  }

  return value;
}

function deepFreeze(value) {
  if (value !== null &&
      typeof value === "object" &&
      !Object.isFrozen(value)) {
    Object.freeze(value);

    for (const child of Object.values(value)) {
      deepFreeze(child);
    }
  }

  return value;
}

function validateReturnedPlan(input, stops, now) {
  const validation = validatePlan(
    { ...input, stops },
    now,
  );

  if (!validation.feasible) {
    return {
      valid: false,
      errors: validation.errors,
    };
  }

  const metrics = scorePlan({
    activities: validation.activities,
    members: input.members,
    budgetCents: input.trip.budgetCents,
    availableMinutes: validation.metrics.availableMinutes,
    travelMinutes: validation.metrics.travelMinutes,
  });

  return {
    valid: true,
    metrics,
    warnings: [
      ...new Set([
        ...validation.warnings,
        ...metrics.warnings,
      ]),
    ],
  };
}

function verifyBaseline(input, result, now) {
  if (result.status !== "feasible") {
    return result;
  }

  const checked = validateReturnedPlan(input, result.stops, now);

  if (!checked.valid) {
    return {
      method: result.method,
      status: "error",
      stops: [],
      metrics: null,
      reasons: [
        "The returned baseline failed the final constraint check.",
        ...checked.errors,
      ],
      warnings: [],
      fallback: "Keep the existing itinerary.",
    };
  }

  return {
    ...result,
    metrics: checked.metrics,
    warnings: [
      ...new Set([
        ...(result.warnings ?? []),
        ...checked.warnings,
      ]),
    ],
  };
}

function verifyOptimizer(input, result, now) {
  if (result.status !== "feasible") {
    return result;
  }

  if (!Array.isArray(result.alternatives) ||
      result.alternatives.length < 1 ||
      result.alternatives.length > 3) {
    return {
      method: "beam",
      status: "error",
      alternatives: [],
      reasons: ["The optimizer returned an invalid alternative list."],
      fallback: "Use a validated baseline or keep the existing itinerary.",
    };
  }

  const alternatives = [];
  const rejected = [];
  const seen = new Set();

  for (const alternative of result.alternatives) {
    const checked = validateReturnedPlan(
      input,
      alternative.stops,
      now,
    );

    if (!checked.valid) {
      rejected.push(...checked.errors);
      continue;
    }

    const key = JSON.stringify(alternative.stops);

    if (seen.has(key)) {
      continue;
    }

    seen.add(key);

    alternatives.push({
      ...alternative,
      metrics: checked.metrics,
      warnings: [
        ...new Set([
          ...(alternative.warnings ?? []),
          ...checked.warnings,
        ]),
      ],
    });
  }

  if (alternatives.length === 0) {
    return {
      method: "beam",
      status: "error",
      alternatives: [],
      reasons: [
        "No optimizer alternative passed the final constraint check.",
        ...new Set(rejected),
      ],
      fallback: "Use a validated baseline or keep the existing itinerary.",
    };
  }

  alternatives.sort(
    (first, second) =>
      second.metrics.objective - first.metrics.objective ||
      first.metrics.totalCostCents - second.metrics.totalCostCents ||
      first.metrics.travelMinutes - second.metrics.travelMinutes,
  );

  return {
    ...result,
    alternatives,
    finalValidationWarnings: rejected.length === 0
      ? []
      : [
          "Some optimizer alternatives failed final validation " +
          "and were excluded.",
          ...new Set(rejected),
        ],
  };
}

function measure(method, operation) {
  const startedAt = performance.now();

  try {
    return {
      elapsedMs: performance.now() - startedAt,
      ...run(),
    };
  } catch (error) {
    return {
      elapsedMs: performance.now() - startedAt,
      result: {
        method,
        status: "error",
        reasons: [
          error instanceof Error
            ? error.message
            : "The planning method failed.",
        ],
      },
    };
  }

  function run() {
    const result = operation();

    return {
      result,
      elapsedMs: performance.now() - startedAt,
    };
  }
}

function differences(optimizer, baseline) {
  if (!optimizer || baseline?.status !== "feasible") {
    return null;
  }

  return {
    objectiveDelta:
      optimizer.objective - baseline.metrics.objective,
    meanCoverageDelta:
      optimizer.meanCoverage - baseline.metrics.meanCoverage,
    minimumCoverageDelta:
      optimizer.minimumCoverage - baseline.metrics.minimumCoverage,
    costDeltaCents:
      optimizer.totalCostCents - baseline.metrics.totalCostCents,
    travelDeltaMinutes:
      optimizer.travelMinutes - baseline.metrics.travelMinutes,
  };
}

function runComparison(
  input,
  {
    now = new Date(),
    beamWidth = 40,
    searchBudgetMs = 2000,
  } = {},
) {
  if (!(now instanceof Date) || Number.isNaN(now.getTime())) {
    throw new TypeError("Supply a valid comparison reference time.");
  }

  let snapshot;

  try {
    const encoded = JSON.stringify(input);

    if (encoded === undefined) {
      throw new TypeError("Planning input is missing.");
    }

    snapshot = deepFreeze(JSON.parse(encoded));
  } catch (_) {
    throw new TypeError("Planning input must be JSON-serializable.");
  }

  const referenceTime = now.toISOString();

  const snapshotId = createHash("sha256")
    .update(JSON.stringify(canonical({
      referenceTime,
      input: snapshot,
    })))
    .digest("hex");

  const fixed = measure(
    "fixed",
    () => verifyBaseline(
      snapshot,
      buildFixedPlan(snapshot, { now }),
      now,
    ),
  );

  const greedy = measure(
    "greedy",
    () => verifyBaseline(
      snapshot,
      buildGreedyPlan(snapshot, { now }),
      now,
    ),
  );

  const optimizer = measure(
    "beam",
    () => verifyOptimizer(
      snapshot,
      buildBeamPlan(snapshot, {
        now,
        beamWidth,
        searchBudgetMs,
      }),
      now,
    ),
  );

  const bestOptimizer = optimizer.result.status === "feasible"
    ? optimizer.result.alternatives[0]
    : null;

  const fallbackMethod = fixed.result.status === "feasible"
    ? "fixed"
    : greedy.result.status === "feasible"
      ? "greedy"
      : null;

  const recommendedMethod = bestOptimizer
    ? "beam"
    : fallbackMethod;

  return {
    schemaVersion: 1,
    snapshotId,
    referenceTime,
    status: recommendedMethod === null ? "no-plan" : "ready",
    methods: {
      fixed,
      greedy,
      optimizer,
    },
    optimizerVersusFixed: differences(
      bestOptimizer?.metrics,
      fixed.result,
    ),
    optimizerVersusGreedy: differences(
      bestOptimizer?.metrics,
      greedy.result,
    ),
    recommendedMethod,
    fallbackUsed: bestOptimizer === null && fallbackMethod !== null,
    message: recommendedMethod === null
      ? "No method returned a validated plan. Keep the existing " +
        "itinerary and review the reported constraints."
      : bestOptimizer === null
        ? "The optimizer did not return a validated plan. " +
          "A validated baseline is available for review."
        : "Review the validated alternatives and their trade-offs. " +
          "Nothing has been applied to the trip.",
  };
}

module.exports = { runComparison };