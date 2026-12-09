const CATEGORIES = [
  "Food", "Culture", "Nature", "Shopping", "Entertainment",
];

const integer = (
  value,
  minimum,
  maximum = Number.MAX_SAFE_INTEGER,
) => Number.isSafeInteger(value) &&
  value >= minimum &&
  value <= maximum;

const id = (value) =>
  typeof value === "string" &&
  /^[A-Za-z0-9_-]{1,128}$/.test(value);

const windowValid = (value) =>
  value &&
  integer(value.startMinute, 0, 1439) &&
  integer(value.endMinute, 1, 1440) &&
  value.startMinute < value.endMinute;

function dateValue(value) {
  if (typeof value !== "string" ||
      !/^\d{4}-\d{2}-\d{2}$/.test(value) ||
      value.startsWith("0000")) {
    return null;
  }

  const parsed = Date.parse(`${value}T00:00:00Z`);

  return Number.isFinite(parsed) &&
    new Date(parsed).toISOString().slice(0, 10) === value
    ? parsed
    : null;
}

function validateIndependently(
  input,
  stops,
  { partial = false } = {},
) {
  const errors = [];
  const fail = (message) => errors.push(message);

  const finish = (metrics = null) => ({
    valid: errors.length === 0,
    errors,
    metrics,
  });

  const trip = input?.trip;
  const start = dateValue(trip?.startDate);
  const end = dateValue(trip?.endDate);

  if (!trip ||
      start === null ||
      end === null ||
      end < start ||
      end - start > 2 * 86400000 ||
      trip.timezone !== "America/New_York" ||
      !integer(trip.budgetCents, 0) ||
      !Array.isArray(input.candidates) ||
      input.candidates.length > 12 ||
      !Array.isArray(input.members) ||
      input.members.length < 1 ||
      input.members.length > 4 ||
      !Array.isArray(stops) ||
      stops.length < 1 ||
      stops.length > 8) {
    fail("Invalid trip, member, candidate, or stop bounds.");
    return finish();
  }

  const dates = [];

  for (let day = start; day <= end; day += 86400000) {
    dates.push(new Date(day).toISOString().slice(0, 10));
  }

  if (!Array.isArray(trip.dayWindows)) {
    fail("Missing daily windows.");
    return finish();
  }

  const windows = new Map();

  for (const window of trip.dayWindows) {
    if (!windowValid(window) ||
        !dates.includes(window.date) ||
        windows.has(window.date)) {
      fail("Invalid or repeated daily window.");
    } else {
      windows.set(window.date, window);
    }
  }

  if (windows.size !== dates.length) {
    fail("Missing daily window.");
  }

  const catalog = new Map();

  for (const activity of input.candidates) {
    if (!id(activity?.id) ||
        activity.id === "origin" ||
        catalog.has(activity.id)) {
      fail("Invalid candidate identity.");
    } else {
      catalog.set(activity.id, activity);
    }
  }

  for (const member of input.members) {
    if (!member ||
        (
          member.requiresStepFree !== null &&
          typeof member.requiresStepFree !== "boolean"
        ) ||
        (
          member.interests !== null &&
          (
            !Array.isArray(member.interests) ||
            member.interests.some(
              (category) => !CATEGORIES.includes(category),
            )
          )
        )) {
      fail("Invalid member preferences.");
    }
  }

  const required = trip.requiredActivityIds;

  if (!Array.isArray(required) ||
      required.length > 8 ||
      required.some((value) => !id(value)) ||
      new Set(required).size !== required.length) {
    fail("Invalid required activities.");
  }

  if (errors.length) {
    return finish();
  }

  const selected = [];
  const seen = new Set();

  const grouped = new Map(
    dates.map((date) => [date, []]),
  );

  let previousDate = "";
  let cost = 0;

  for (const stop of stops) {
    const activity = catalog.get(stop?.activityId);

    if (!activity ||
        seen.has(stop.activityId) ||
        !dates.includes(stop.date) ||
        !integer(stop.startMinute, 0, 1439)) {
      fail("Missing, repeated, or invalid stop.");
      continue;
    }

    seen.add(stop.activityId);

    if (stop.date < previousDate) {
      fail("Dates are not ordered.");
    }

    previousDate = stop.date;

    if (activity.available !== true ||
        !CATEGORIES.includes(activity.category) ||
        !integer(activity.durationMinutes, 1, 1440) ||
        !integer(activity.estimatedCostCents, 0)) {
      fail("Unavailable activity or invalid activity data.");
      continue;
    }

    if (input.members.some(
      (member) => member.requiresStepFree === true,
    ) && activity.stepFree !== true) {
      fail("Required accessibility is unconfirmed.");
    }

    const endMinute =
      stop.startMinute + activity.durationMinutes;

    const day = windows.get(stop.date);

    if (stop.startMinute < day.startMinute ||
        endMinute > day.endMinute) {
      fail("Daily time bound exceeded.");
    }

    if (!Array.isArray(activity.openingWindows) ||
        !activity.openingWindows.some(
          (opening) => windowValid(opening) &&
            opening.date === stop.date &&
            opening.startMinute <= stop.startMinute &&
            opening.endMinute >= endMinute,
        )) {
      fail("Opening window is unconfirmed.");
    }

    if (activity.seasonMonths != null &&
        (
          !Array.isArray(activity.seasonMonths) ||
          activity.seasonMonths.some(
            (month) => !integer(month, 1, 12),
          ) ||
          !activity.seasonMonths.includes(
            Number(stop.date.slice(5, 7)),
          )
        )) {
      fail("Activity is out of season.");
    }

    cost += activity.estimatedCostCents;

    if (!Number.isSafeInteger(cost)) {
      fail("Cost arithmetic overflow.");
    }

    grouped.get(stop.date).push({
      id: activity.id,
      start: stop.startMinute,
      end: endMinute,
    });

    selected.push({
      activity,
      date: stop.date,
    });
  }

  if (!partial &&
      required.some((value) => !seen.has(value))) {
    fail("Required activity is absent.");
  }

  if (cost > trip.budgetCents) {
    fail("Budget exceeded.");
  }

  let travel = 0;

  const leg = (from, to) => {
    const minutes = input.travelTimes?.[from]?.[to];

    if (!integer(minutes, 0, 1440)) {
      fail("Missing or invalid travel leg.");
      return 0;
    }

    travel += minutes;
    return minutes;
  };

  for (const [date, daily] of grouped) {
    if (!daily.length) {
      continue;
    }

    let previous = "origin";
    let finishMinute = windows.get(date).startMinute;

    for (const stop of daily) {
      if (finishMinute + leg(previous, stop.id) >
          stop.start) {
        fail("Overlap or travel buffer violation.");
      }

      previous = stop.id;
      finishMinute = stop.end;
    }

    if (finishMinute + leg(previous, "origin") >
        windows.get(date).endMinute) {
      fail("Return travel exceeds the day.");
    }
  }

  if (errors.length) {
    return finish();
  }

  const categories = new Set(
    selected.map((entry) => entry.activity.category),
  );

  const coverage = input.members.map((member) => {
    if (member.interests === null) {
      return null;
    }

    const interests = [...new Set(member.interests)];

    return interests.length
      ? interests.filter(
          (category) => categories.has(category),
        ).length / interests.length
      : 0.5;
  });

  const known = coverage.filter(
    (value) => value !== null,
  );

  const mean = known.length
    ? known.reduce((sum, value) => sum + value, 0) /
      known.length
    : 0.5;

  const minimum = known.length
    ? Math.min(...known)
    : 0.5;

  const maximum = known.length
    ? Math.max(...known)
    : 0.5;

  const available = [...windows.values()].reduce(
    (sum, day) =>
      sum + day.endMinute - day.startMinute,
    0,
  );

  const rainy = selected.filter(
    ({ activity, date }) => {
      const weather = activity.weatherByDate?.[date];

      const probability =
        weather?.precipitationProbabilityPercent;

      return activity.outdoors === true &&
        weather?.status === "available" &&
        typeof probability === "number" &&
        Number.isFinite(probability) &&
        probability >= 60 &&
        probability <= 100;
    },
  ).length;

  const baseObjective =
    0.45 * mean +
    0.25 * minimum -
    0.15 * (
      trip.budgetCents === 0
        ? 0
        : cost / trip.budgetCents
    ) -
    0.15 * travel / available;

  const weatherPenalty =
    0.10 * rainy / selected.length;

  return finish({
    totalCostCents: cost,
    travelMinutes: travel,
    availableMinutes: available,
    meanCoverage: mean,
    minimumCoverage: minimum,
    maximumCoverage: maximum,
    coverageGap: maximum - minimum,
    baseObjective,
    weatherPenalty,
    objective: baseObjective - weatherPenalty,
    unknownMemberCount: coverage.filter(
      (value) => value === null,
    ).length,
    neutralMemberCount: input.members.filter(
      (member) => member.interests?.length === 0,
    ).length,
  });
}

module.exports = { validateIndependently };