const fs = require("node:fs");
const path = require("node:path");
const os = require("node:os");
const { performance } = require("node:perf_hooks");
const { createHash } = require("node:crypto");

const {
  buildFixedPlan,
} = require("../planner/fixed_planner");

const {
  buildGreedyPlan,
} = require("../planner/greedy_planner");

const {
  buildBeamPlan,
} = require("../planner/beam_planner");

const {
  validateIndependently,
} = require("../evaluation/independent_validator");

const {
  buildExhaustiveReference,
} = require("../evaluation/exhaustive_reference");

const root = path.resolve(
  __dirname,
  "../../evaluation",
);

const encoded = fs.readFileSync(
  path.join(root, "scenarios.json"),
  "utf8",
);

const dataset = JSON.parse(encoded);

if (dataset.schemaVersion !== 1 ||
    dataset.cases?.length !== 24 ||
    dataset.cases.filter(
      (entry) => entry.split === "development",
    ).length !== 8 ||
    dataset.cases.filter(
      (entry) => entry.split === "heldout",
    ).length !== 16 ||
    new Set(
      dataset.cases.map((entry) => entry.id),
    ).size !== 24) {
  throw new Error(
    "Expected the frozen 8-development/16-held-out dataset.",
  );
}

function freeze(value) {
  if (value &&
      typeof value === "object" &&
      !Object.isFrozen(value)) {
    Object.freeze(value);
    Object.values(value).forEach(freeze);
  }

  return value;
}

function percentile(values, fraction) {
  const sorted = values
    .filter(Number.isFinite)
    .sort((a, b) => a - b);

  return sorted.length
    ? sorted[
        Math.max(
          0,
          Math.ceil(sorted.length * fraction) - 1,
        )
      ]
    : null;
}

function run(input, name, options) {
  const begin = performance.now();

  try {
    const result = name === "fixed"
      ? buildFixedPlan(input, options)
      : name === "greedy"
        ? buildGreedyPlan(input, options)
        : buildBeamPlan(input, options);

    const elapsedMs = performance.now() - begin;

    const plans = result.status !== "feasible"
      ? []
      : name === "optimizer"
        ? result.alternatives ?? []
        : [{
            stops: result.stops,
            metrics: result.metrics,
          }];

    const checks = plans.map((plan) => {
      const checked = validateIndependently(
        input,
        plan.stops,
      );

      const metricErrors = [];

      if (checked.valid) {
        for (const [key, value] of
          Object.entries(checked.metrics)) {
          if (typeof plan.metrics?.[key] !== "number" ||
              !Number.isFinite(plan.metrics[key]) ||
              Math.abs(plan.metrics[key] - value) > 1e-9) {
            metricErrors.push(key);
          }
        }
      }

      return {
        stops: plan.stops,
        ...checked,
        metricErrors,
      };
    });

    const valid = checks.filter(
      (check) => check.valid &&
        !check.metricErrors.length,
    );

    valid.sort(
      (a, b) =>
        b.metrics.objective - a.metrics.objective,
    );

    return {
      status: result.status,
      elapsedMs,
      searchElapsedMs:
        Number.isFinite(result.searchElapsedMs)
          ? result.searchElapsedMs
          : null,
      searchStatus: result.searchStatus ?? null,
      fallbackUsed: result.usedFixedFallback === true,
      reasons: result.reasons ?? [],
      checks,
      best: valid[0]?.metrics ?? null,
      malformedResult:
        result.status === "feasible" &&
        checks.length === 0,
    };
  } catch (error) {
    return {
      status: "error",
      elapsedMs: performance.now() - begin,
      reasons: [
        String(error.message ?? "Method failed"),
      ],
      checks: [],
      best: null,
      malformedResult: false,
      fallbackUsed: false,
      searchElapsedMs: null,
    };
  }
}

const rows = [];

for (const scenario of dataset.cases) {
  const input = freeze(scenario.input);

  if (scenario.expected.feasible &&
      !validateIndependently(
        input,
        scenario.expected.witness,
      ).valid) {
    throw new Error(
      `Frozen witness is invalid: ${scenario.id}`,
    );
  }

  const reference = buildExhaustiveReference(input);

  const options = {
    now: new Date(scenario.referenceTime),
    beamWidth: 40,
    searchBudgetMs: scenario.searchBudgetMs,
  };

  const methods = {};

  for (const method of [
    "fixed", "greedy", "optimizer",
  ]) {
    const warmup = run(input, method, options);

    const runs = Array.from(
      { length: 5 },
      () => run(input, method, options),
    );

    const scores = runs
      .map((result) => result.best?.objective)
      .filter(Number.isFinite);

    const score = percentile(scores, 0.5);

    methods[method] = {
      warmupElapsedMs: warmup.elapsedMs,
      runs,
      feasibleRuns: runs.filter(
        (result) => result.best !== null,
      ).length,
      medianMs: percentile(
        runs.map((result) => result.elapsedMs),
        0.5,
      ),
      p95Ms: percentile(
        runs.map((result) => result.elapsedMs),
        0.95,
      ),
      medianSearchMs: percentile(
        runs.map((result) => result.searchElapsedMs),
        0.5,
      ),
      p95SearchMs: percentile(
        runs.map((result) => result.searchElapsedMs),
        0.95,
      ),
      medianObjective: score,
      referenceGap:
        reference.status === "optimal" &&
        score !== null
          ? (
              reference.metrics.objective - score
            ) / Math.max(
              1,
              Math.abs(reference.metrics.objective),
            )
          : null,
    };
  }

  rows.push({
    id: scenario.id,
    split: scenario.split,
    label: scenario.label,
    group: scenario.group,
    expectedFeasible: scenario.expected.feasible,
    reference,
    methods,
  });

  console.log(
    `Evaluated ${scenario.id}: ${scenario.label}`,
  );
}

const heldout = rows.filter(
  (row) => row.split === "heldout",
);

const allRuns = heldout.flatMap(
  (row) => Object.values(row.methods).flatMap(
    (method) => method.runs,
  ),
);

const checks = allRuns.flatMap(
  (result) => result.checks,
);

const optimizerFeasibleCases = heldout.filter(
  (row) => row.expectedFeasible,
);

const feasibleAttempts = optimizerFeasibleCases.flatMap(
  (row) => row.methods.optimizer.runs,
);

const infeasibleAttempts = heldout
  .filter((row) => !row.expectedFeasible)
  .flatMap((row) => row.methods.optimizer.runs);

const successRate = feasibleAttempts.filter(
  (result) => result.best !== null,
).length / feasibleAttempts.length;

const invalidPlans = checks.filter(
  (check) => !check.valid,
).length;

const metricMismatches = checks.filter(
  (check) => check.metricErrors.length,
).length;

const infeasibleHandled = infeasibleAttempts.every(
  (result) => result.status === "no-plan" &&
    result.checks.length === 0 &&
    result.reasons.length > 0,
);

const summary = {
  heldoutCases: heldout.length,
  repetitionsPerMethod: 5,
  returnedPlans: checks.length,
  invalidPlans,
  hardConstraintViolationRate: checks.length
    ? invalidPlans / checks.length
    : null,
  metricMismatches,
  malformedResults: allRuns.filter(
    (result) => result.malformedResult,
  ).length,
  runtimeErrors: allRuns.filter(
    (result) => result.status === "error",
  ).length,
  optimizerFeasibleRate: successRate,
  optimizerInfeasibleCasesHandled: infeasibleHandled,
  optimizerP95SearchMs: percentile(
    heldout.flatMap(
      (row) => row.methods.optimizer.runs.map(
        (result) => result.searchElapsedMs,
      ),
    ),
    0.95,
  ),
  partialOptimizerRuns: heldout.flatMap(
    (row) => row.methods.optimizer.runs,
  ).filter(
    (result) => result.searchStatus === "partial",
  ).length,
  optimizerFallbackRuns: heldout.flatMap(
    (row) => row.methods.optimizer.runs,
  ).filter(
    (result) => result.fallbackUsed,
  ).length,
  referenceCompleteCases: heldout.filter(
    (row) => ["optimal", "infeasible"]
      .includes(row.reference.status),
  ).length,
  optimizerWinsOverGreedy: heldout.filter(
    (row) =>
      row.methods.optimizer.medianObjective !== null &&
      row.methods.greedy.medianObjective !== null &&
      row.methods.optimizer.medianObjective >
        row.methods.greedy.medianObjective + 1e-9,
  ).length,
  optimizerRegressionsAgainstGreedy: heldout.filter(
    (row) =>
      row.methods.optimizer.medianObjective !== null &&
      row.methods.greedy.medianObjective !== null &&
      row.methods.optimizer.medianObjective <
        row.methods.greedy.medianObjective - 1e-9,
  ).length,
};

const acceptance = {
  zeroInvalidPlans:
    invalidPlans === 0 && checks.length > 0,
  metricsMatchIndependentCalculation:
    metricMismatches === 0,
  validOutputShapes:
    summary.malformedResults === 0,
  noRuntimeErrors:
    summary.runtimeErrors === 0,
  warmSearchRuntimeTarget:
    summary.optimizerP95SearchMs !== null &&
    summary.optimizerP95SearchMs <= 2000,
  allMethodsHandleInfeasibleCases: heldout
    .filter((row) => !row.expectedFeasible)
    .every(
      (row) => Object.values(row.methods).every(
        (method) => method.runs.every(
          (result) => result.status === "no-plan" &&
            !result.checks.length &&
            result.reasons.length > 0,
        ),
      ),
    ),
  optimizerFeasibilityTarget:
    successRate >= 0.9,
  infeasibleHandlingTarget:
    infeasibleHandled,
  referenceConsistency: rows.every(
    (row) => row.reference.status !== "optimal" ||
      Object.values(row.methods).every(
        (method) => method.medianObjective === null ||
          method.medianObjective <=
            row.reference.metrics.objective + 1e-9,
      ),
  ),
};

const report = {
  schemaVersion: 1,
  measuredAt: new Date().toISOString(),
  datasetSha256: createHash("sha256")
    .update(encoded)
    .digest("hex"),
  frozenAt: dataset.frozenAt,
  environment: {
    node: process.version,
    platform: process.platform,
    architecture: process.arch,
    cpu: os.cpus()[0]?.model ?? "unknown",
    logicalCpus: os.cpus().length,
  },
  timingDisclosure:
    "One warmup and five measured local runs per method/case. " +
    "P95 is nearest-rank over five samples. These are not Cloud " +
    "Functions cold-start or network measurements.",
  cloudColdStartMs: null,
  summary,
  acceptance,
  cases: rows,
};

const directory = path.join(root, "results");

fs.mkdirSync(directory, { recursive: true });

const name = `run-${Date.now()}`;

fs.writeFileSync(
  path.join(directory, `${name}.json`),
  JSON.stringify(report, null, 2) + "\n",
);

const text = [
  "# TropicaGuide planner evaluation",
  "",
  report.timingDisclosure,
  "",
  `Dataset SHA-256: ${report.datasetSha256}`,
  "",
  "## Held-out summary",
  "",
  "```json",
  JSON.stringify(summary, null, 2),
  "```",
  "",
  "## Per-case results",
  "",
  "Development rows are not part of the held-out summary.",
  "",
  "| Case | Split | Method | Feasible runs | Median ms | P95 ms | Median objective | Reference gap |",
  "|---|---|---|---:|---:|---:|---:|---:|",
  ...rows.flatMap(
    (row) => Object.entries(row.methods).map(
      ([method, result]) =>
        `| ${row.id} | ${row.split} | ${method} | ` +
        `${result.feasibleRuns}/5 | ` +
        `${result.medianMs.toFixed(3)} | ` +
        `${result.p95Ms.toFixed(3)} | ` +
        `${result.medianObjective?.toFixed(6) ?? "n/a"} | ` +
        `${result.referenceGap?.toFixed(6) ?? "n/a"} |`,
    ),
  ),
  "",
  "## Remaining evidence",
  "",
  "Cloud cold-start timing, Firebase-console delivery evidence, " +
  "two-client convergence, and installed Android behavior " +
  "require separate verification.",
  "",
];

fs.writeFileSync(
  path.join(directory, `${name}.md`),
  text.join("\n"),
);

console.log(JSON.stringify({
  summary,
  acceptance,
}, null, 2));

console.log(
  `Reports: evaluation/results/${name}.json and ${name}.md`,
);

if (Object.values(acceptance).some(
  (value) => !value,
)) {
  process.exitCode = 1;
}