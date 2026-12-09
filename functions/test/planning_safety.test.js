const assert = require("node:assert/strict");
const { test } = require("node:test");

const {
  consentedPlanningPreferences,
} = require("../planning_preferences");

const {
  travelMinutes,
  scheduleIssues,
  introducedScheduleError,
} = require("../itinerary_schedule");

function preferences(overrides = {}) {
  return {
    revision: 1,
    interests: ["Nature", "Culture"],
    dailyBudgetCents: 2500,
    requiresStepFree: true,
    sharePlanningPreferences: true,
    ...overrides,
  };
}

function stop(overrides = {}) {
  return {
    activityId: null,
    title: "Custom stop",
    date: "2026-12-10",
    startMinute: 540,
    durationMinutes: 60,
    ...overrides,
  };
}

function customSchedule(secondStart = 615) {
  return new Map([
    ["first", stop({ title: "First stop" })],
    ["second", stop({
      title: "Second stop",
      startMinute: secondStart,
    })],
  ]);
}

test("Missing or revoked consent excludes planning preferences", () => {
  for (const data of [
    null,
    undefined,
    {},
    preferences({ sharePlanningPreferences: false }),
    preferences({ sharePlanningPreferences: "true" }),
  ]) {
    assert.equal(consentedPlanningPreferences(data), null);
  }
});

test("Consented preferences expose only allowed planning fields", () => {
  const input = preferences({
    displayName: "Private traveler",
    email: "private@example.com",
  });

  assert.deepEqual(consentedPlanningPreferences(input), {
    interests: ["Culture", "Nature"],
    dailyBudgetCents: 2500,
    requiresStepFree: true,
  });

  assert.deepEqual(input.interests, ["Nature", "Culture"]);
});

test("Returned interests do not share mutable storage with the profile", () => {
  const input = preferences();
  const result = consentedPlanningPreferences(input);

  result.interests.push("Food");

  assert.deepEqual(input.interests, ["Nature", "Culture"]);
});

test("Empty interests and zero or unspecified budgets are valid", () => {
  for (const dailyBudgetCents of [0, null]) {
    assert.deepEqual(
      consentedPlanningPreferences(preferences({
        interests: [],
        dailyBudgetCents,
        requiresStepFree: false,
      })),
      {
        interests: [],
        dailyBudgetCents,
        requiresStepFree: false,
      },
    );
  }
});

test("Malformed consenting profiles fail instead of becoming valid signals", () => {
  for (const overrides of [
    { revision: 0 },
    { revision: 1.5 },
    { interests: ["Unknown"] },
    { interests: ["Food", "Food"] },
    { interests: null },
    { dailyBudgetCents: -1 },
    { dailyBudgetCents: "2500" },
    { requiresStepFree: "true" },
  ]) {
    assert.throws(
      () => consentedPlanningPreferences(preferences(overrides)),
      TypeError,
    );
  }
});

test("Reading updated consent excludes a previously allowed profile", () => {
  const input = preferences();

  assert.notEqual(consentedPlanningPreferences(input), null);

  input.sharePlanningPreferences = false;

  assert.equal(consentedPlanningPreferences(input), null);
});

test("Custom and missing locations require fifteen travel minutes", () => {
  assert.equal(
    travelMinutes(stop(), stop(), new Map()),
    15,
  );
});

test("The same valid catalog location needs no transfer time", () => {
  const catalog = new Map([
    ["museum", {
      destinationId: "atlanta",
      latitude: 33.79,
      longitude: -84.38,
    }],
  ]);

  assert.equal(
    travelMinutes(
      stop({ activityId: "museum" }),
      stop({ activityId: "museum" }),
      catalog,
    ),
    0,
  );
});

test("Known distinct locations receive a distance-based walking buffer", () => {
  const catalog = new Map([
    ["first", {
      destinationId: "atlanta",
      latitude: 33.79,
      longitude: -84.38,
    }],
    ["second", {
      destinationId: "atlanta",
      latitude: 33.80,
      longitude: -84.38,
    }],
  ]);

  const minutes = travelMinutes(
    stop({ activityId: "first" }),
    stop({ activityId: "second" }),
    catalog,
  );

  assert.ok(minutes >= 21 && minutes <= 23);
});

test("An exact travel buffer passes and one minute less fails", () => {
  assert.deepEqual(
    scheduleIssues(customSchedule(615), new Map()),
    [],
  );

  const issues = scheduleIssues(
    customSchedule(614),
    new Map(),
  );

  assert.equal(issues.length, 1);
  assert.equal(issues[0].required, 15);
  assert.equal(issues[0].shortfall, 1);
});

test("Stops on separate dates do not require an overnight transfer gap", () => {
  const stops = new Map([
    ["first", stop({
      startMinute: 1380,
      durationMinutes: 60,
    })],
    ["second", stop({
      date: "2026-12-11",
      startMinute: 0,
    })],
  ]);

  assert.deepEqual(scheduleIssues(stops, new Map()), []);
});

test("Travel validation uses chronological order rather than map insertion order", () => {
  const stops = customSchedule(614);
  const reversed = new Map([...stops].reverse());

  assert.deepEqual(
    scheduleIssues(reversed, new Map()),
    scheduleIssues(stops, new Map()),
  );
});

test("A new insufficient travel gap is rejected", () => {
  const error = introducedScheduleError(
    customSchedule(615),
    customSchedule(614),
    new Map(),
  );

  assert.match(error, /at least 15 minutes/);
});

test("An unchanged legacy gap is allowed while a worsened gap is rejected", () => {
  const original = customSchedule(610);

  assert.equal(
    introducedScheduleError(original, customSchedule(610), new Map()),
    null,
  );

  assert.equal(
    introducedScheduleError(original, customSchedule(612), new Map()),
    null,
  );

  assert.match(
    introducedScheduleError(original, customSchedule(609), new Map()),
    /at least 15 minutes/,
  );
});

test("Repairing an existing travel gap is accepted", () => {
  assert.equal(
    introducedScheduleError(
      customSchedule(610),
      customSchedule(615),
      new Map(),
    ),
    null,
  );
});