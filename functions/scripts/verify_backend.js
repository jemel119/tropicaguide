const { spawnSync } = require("node:child_process");
const {
  mkdirSync,
  writeFileSync,
} = require("node:fs");
const path = require("node:path");

const root = path.resolve(__dirname, "../..");

const suites = [
  {
    name: "Profile security rules",
    file: "test/firestore/profile_rules.test.mjs",
  },
  {
    name: "Trip security rules",
    file: "test/firestore/trip_rules.test.mjs",
  },
  {
    name: "Trip creation commands",
    file: "functions/test/trip_commands.test.js",
  },
  {
    name: "Planning consent and travel buffers",
    file: "functions/test/planning_safety.test.js",
  },
  {
    name: "Itinerary transactions",
    file: "functions/test/itinerary_commands.test.js",
  },
  {
    name: "Packing transactions",
    file: "functions/test/packing_commands.test.js",
  },
  {
    name: "Collaboration transactions",
    file: "functions/test/collaboration_commands.test.js",
  },
  {
    name: "Inbox notification creation",
    file: "functions/test/notification_commands.test.js",
  },
];

function main() {
  if (process.env.FIRESTORE_EMULATOR_HOST !== "127.0.0.1:8080") {
    throw new Error(
      "Run this script through the Firestore emulator. " +
      "FIRESTORE_EMULATOR_HOST must be 127.0.0.1:8080.",
    );
  }

  const startedAt = new Date().toISOString();
  const runName = `backend-${Date.now()}`;
  const directory = path.join(root, "evaluation", "backend", runName);

  mkdirSync(directory, { recursive: true });

  const results = [];

  for (const [index, suite] of suites.entries()) {
    console.log(`\n[${index + 1}/${suites.length}] ${suite.name}`);

    const start = performance.now();

    const execution = spawnSync(
      process.execPath,
      ["--test", "--test-reporter=tap", suite.file],
      {
        cwd: root,
        encoding: "utf8",
        env: {
          ...process.env,
          GCLOUD_PROJECT: "demo-tropicaguide",
          GOOGLE_CLOUD_PROJECT: "demo-tropicaguide",
        },
        timeout: 300_000,
        maxBuffer: 20 * 1024 * 1024,
      },
    );

    const stdout = execution.stdout ?? "";
    const stderr = execution.stderr ?? "";

    process.stdout.write(stdout);
    process.stderr.write(stderr);

    const logName = `${String(index + 1).padStart(2, "0")}.log`;

    writeFileSync(
      path.join(directory, logName),
      [
        `Suite: ${suite.name}`,
        `File: ${suite.file}`,
        "",
        stdout,
        stderr,
        execution.error ? String(execution.error) : "",
      ].join("\n"),
    );

    const passed = execution.status === 0 && !execution.error;

    results.push({
      name: suite.name,
      file: suite.file,
      passed,
      exitCode: execution.status,
      signal: execution.signal ?? null,
      durationMs: Math.round(performance.now() - start),
      error: execution.error?.message ?? null,
      log: logName,
    });

    console.log(passed ? "Suite passed." : "Suite failed.");
  }

  const passed = results.every((result) => result.passed);

  const report = {
    schemaVersion: 1,
    startedAt,
    completedAt: new Date().toISOString(),
    projectId: "demo-tropicaguide",
    firestoreEmulatorHost: process.env.FIRESTORE_EMULATOR_HOST,
    nodeVersion: process.version,
    platform: process.platform,
    executionMode: "Sequential test files against the Firestore emulator",
    passed,
    passedSuites: results.filter((result) => result.passed).length,
    totalSuites: results.length,
    limitations: [
      "Does not verify deployed Cloud Function trigger wiring.",
      "Does not verify FCM acceptance or phone notification delivery.",
      "Does not measure two-device synchronization latency.",
      "Does not verify Storage rules or media uploads.",
      "Does not replace device, offline, or state-restoration checks.",
      "Passing suites establish only their implemented assertions.",
    ],
    results,
  };

  writeFileSync(
    path.join(directory, "results.json"),
    `${JSON.stringify(report, null, 2)}\n`,
  );

  const markdown = [
    "# Backend verification",
    "",
    `Started: ${report.startedAt}`,
    "",
    `Completed: ${report.completedAt}`,
    "",
    `Environment: Node ${report.nodeVersion}; ${report.platform}`,
    "",
    `Project: ${report.projectId}`,
    "",
    `Result: ${report.passedSuites}/${report.totalSuites} suites passed`,
    "",
    "| Suite | Result | Duration | Log |",
    "|---|---|---|---|",
    ...results.map((result) =>
      `| ${result.name} | ${result.passed ? "PASS" : "FAIL"} | ` +
      `${(result.durationMs / 1000).toFixed(2)} s | ` +
      `[Log](${result.log}) |`,
    ),
    "",
    "## Scope and limitations",
    "",
    ...report.limitations.map((limitation) => `- ${limitation}`),
    "",
  ].join("\n");

  writeFileSync(path.join(directory, "results.md"), markdown);

  console.log(
    `\nBackend verification: ${report.passedSuites}/${report.totalSuites} suites passed.`,
  );

  console.log(`Reports saved to evaluation/backend/${runName}/`);

  process.exitCode = passed ? 0 : 1;
}

try {
  main();
} catch (error) {
  console.error(error);
  process.exitCode = 1;
}