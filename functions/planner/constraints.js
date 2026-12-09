const { CATEGORIES } = require("./scoring");

const MAX_CANDIDATES = 12;
const MAX_STOPS = 8;
const DAY_MS = 86400000;
const FRESHNESS_MS = 30 * DAY_MS;

function validId(value) {
  return typeof value === "string" &&
    /^[A-Za-z0-9_-]{1,128}$/.test(value);
}

function calendarDate(value) {
  if (typeof value !== "string" ||
      !/^\d{4}-\d{2}-\d{2}$/.test(value) ||
      value.startsWith("0000")) {
    return null;
  }

  const date = new Date(`${value}T00:00:00.000Z`);

  return !Number.isNaN(date.getTime()) &&
    date.toISOString().slice(0, 10) === value
    ? date
    : null;
}

function validWindow(window) {
  return window !== null &&
    typeof window === "object" &&
    Number.isInteger(window.startMinute) &&
    Number.isInteger(window.endMinute) &&
    window.startMinute >= 0 &&
    window.endMinute <= 1440 &&
    window.startMinute < window.endMinute;
}

function validatePlan(input, now = new Date()) {
  const errors = [];
  const warnings = [];

  function result(metrics = null, activities = []) {
    return {
      feasible: errors.length === 0,
      errors: [...new Set(errors)],
      warnings: [...new Set(warnings)],
      metrics: errors.length === 0 ? metrics : null,
      activities: errors.length === 0 ? activities : [],
    };
  }

  if (!input || typeof input !== "object") {
    errors.push("Planner input is missing.");
    return result();
  }

  const { trip, candidates, members, stops, travelTimes } = input;

  if (!trip ||
      trip.timezone !== "America/New_York" ||
      !Number.isSafeInteger(trip.budgetCents) ||
      trip.budgetCents < 0) {
    errors.push("Supply an Atlanta trip with a valid budget and timezone.");
    return result();
  }

  if (!(now instanceof Date) || Number.isNaN(now.getTime())) {
    errors.push("The planning reference time is invalid.");
    return result();
  }

  const start = calendarDate(trip.startDate);
  const end = calendarDate(trip.endDate);

  if (!start || !end || end < start ||
      (end.getTime() - start.getTime()) / DAY_MS + 1 > 3) {
    errors.push("The trip must contain one to three valid calendar days.");
    return result();
  }

  if (!Array.isArray(candidates) ||
      candidates.length > MAX_CANDIDATES ||
      !Array.isArray(stops) ||
      stops.length < 1 ||
      stops.length > MAX_STOPS ||
      !Array.isArray(members) ||
      members.length < 1 ||
      members.length > 4) {
    errors.push(
      "Supply up to 12 candidates, one to eight stops, and one to four members.",
    );
    return result();
  }

  if (!travelTimes ||
      typeof travelTimes !== "object" ||
      Array.isArray(travelTimes)) {
    errors.push("A labeled travel-time matrix is required.");
    return result();
  }

  const dates = [];

  for (let time = start.getTime(); time <= end.getTime(); time += DAY_MS) {
    dates.push(new Date(time).toISOString().slice(0, 10));
  }

  const dayWindows = new Map();

  if (!Array.isArray(trip.dayWindows)) {
    errors.push("Daily planning windows are required.");
    return result();
  }

  for (const window of trip.dayWindows) {
    if (!window ||
        !dates.includes(window.date) ||
        !validWindow(window) ||
        dayWindows.has(window.date)) {
      errors.push("Each trip date needs one valid daily planning window.");
      return result();
    }

    dayWindows.set(window.date, window);
  }

  if (dayWindows.size !== dates.length) {
    errors.push("A daily planning window is missing.");
    return result();
  }

  const availableMinutes = [...dayWindows.values()]
    .reduce(
      (sum, window) => sum + window.endMinute - window.startMinute,
      0,
    );

  let requiresStepFree = false;

  for (const member of members) {
    if (!member ||
        !Object.hasOwn(member, "requiresStepFree") ||
        (member.requiresStepFree !== null &&
          typeof member.requiresStepFree !== "boolean")) {
      errors.push(
        "Each member needs an explicit accessibility value or unknown status.",
      );
      return result();
    }

    if (member.requiresStepFree === true) {
      requiresStepFree = true;
    }

    if (member.requiresStepFree === null) {
      warnings.push(
        "Some member accessibility requirements are unknown. " +
        "The plan cannot establish accessibility suitability for everyone.",
      );
    }
  }

  const byId = new Map();

  for (const candidate of candidates) {
    if (!candidate ||
        !validId(candidate.id) ||
        candidate.id === "origin" ||
        byId.has(candidate.id)) {
      errors.push("Candidate activity IDs must be valid and unique.");
      return result();
    }

    byId.set(candidate.id, candidate);
  }

  const requiredIds = trip.requiredActivityIds;

  if (!Array.isArray(requiredIds) ||
      requiredIds.length > MAX_STOPS ||
      requiredIds.some((id) => !validId(id)) ||
      new Set(requiredIds).size !== requiredIds.length) {
    errors.push("The required-activity list is invalid.");
    return result();
  }

  const scheduledIds = new Set();
  const selected = [];
  const days = new Map(dates.map((date) => [date, []]));

  let totalCostCents = 0;
  let previousDate = null;

  for (const stop of stops) {
    if (!stop ||
        !validId(stop.activityId) ||
        !dates.includes(stop.date) ||
        !Number.isInteger(stop.startMinute) ||
        stop.startMinute < 0 ||
        stop.startMinute >= 1440) {
      errors.push("A scheduled stop has an invalid activity, date, or time.");
      continue;
    }

    if (previousDate !== null && stop.date < previousDate) {
      errors.push("Stops must be ordered by trip date.");
    }

    previousDate = stop.date;

    if (scheduledIds.has(stop.activityId)) {
      errors.push("An activity cannot be scheduled twice.");
      continue;
    }

    scheduledIds.add(stop.activityId);

    const activity = byId.get(stop.activityId);

    if (!activity) {
      errors.push(`Activity ${stop.activityId} is missing from the catalog.`);
      continue;
    }

    if (activity.available !== true) {
      errors.push(`Activity ${activity.id} is unavailable or unconfirmed.`);
      continue;
    }

    if (!CATEGORIES.includes(activity.category) ||
        !Number.isSafeInteger(activity.estimatedCostCents) ||
        activity.estimatedCostCents < 0 ||
        !Number.isInteger(activity.durationMinutes) ||
        activity.durationMinutes < 1 ||
        activity.durationMinutes > 1440) {
      errors.push(`Activity ${activity.id} has invalid planning information.`);
      continue;
    }

    if (requiresStepFree && activity.stepFree !== true) {
      errors.push(
        `Activity ${activity.id} cannot satisfy required step-free access.`,
      );
    } else if (activity.stepFree === null ||
               activity.stepFree === undefined) {
      warnings.push(
        `Step-free access is unconfirmed for activity ${activity.id}.`,
      );
    }

    const finish = stop.startMinute + activity.durationMinutes;
    const day = dayWindows.get(stop.date);

    if (stop.startMinute < day.startMinute || finish > day.endMinute) {
      errors.push(
        `Activity ${activity.id} falls outside the daily planning window.`,
      );
    }

    const openingWindows = activity.openingWindows;

    if (!Array.isArray(openingWindows) ||
        !openingWindows.some(
          (window) => window &&
            window.date === stop.date &&
            validWindow(window) &&
            stop.startMinute >= window.startMinute &&
            finish <= window.endMinute,
        )) {
      errors.push(
        `Opening hours do not confirm activity ${activity.id} at this time.`,
      );
    }

    if (activity.seasonMonths == null) {
      warnings.push(
        `Season information is unknown for activity ${activity.id}.`,
      );
    } else if (!Array.isArray(activity.seasonMonths) ||
               activity.seasonMonths.some(
                 (month) => !Number.isInteger(month) ||
                   month < 1 || month > 12,
               ) ||
               !activity.seasonMonths.includes(
                 Number(stop.date.slice(5, 7)),
               )) {
      errors.push(
        `Activity ${activity.id} is outside its confirmed season.`,
      );
    }

    const verifiedAt = typeof activity.verifiedAt === "string"
      ? new Date(activity.verifiedAt)
      : null;

    if (!verifiedAt ||
        Number.isNaN(verifiedAt.getTime()) ||
        verifiedAt > now ||
        now.getTime() - verifiedAt.getTime() >= FRESHNESS_MS) {
      warnings.push(
        `Activity ${activity.id} has missing or outdated verification data.`,
      );
    }

    if (activity.estimatedCostCents >
        Number.MAX_SAFE_INTEGER - totalCostCents) {
      errors.push("The total activity cost is too large.");
      continue;
    }

    totalCostCents += activity.estimatedCostCents;
    selected.push({
      ...activity,
      scheduledDate: stop.date,
    });

    days.get(stop.date).push({
      activityId: activity.id,
      startMinute: stop.startMinute,
      endMinute: finish,
    });
  }

  for (const id of requiredIds) {
    if (!scheduledIds.has(id)) {
      errors.push(`Required activity ${id} is not scheduled.`);
    }
  }

  if (totalCostCents > trip.budgetCents) {
    errors.push("The plan exceeds the trip budget.");
  }

  function readTravel(from, to) {
    const row = Object.hasOwn(travelTimes, from)
      ? travelTimes[from]
      : null;

    const minutes = row &&
      typeof row === "object" &&
      Object.hasOwn(row, to)
      ? row[to]
      : null;

    if (!Number.isInteger(minutes) || minutes < 0 || minutes > 1440) {
      errors.push(`Travel time from ${from} to ${to} is unknown or invalid.`);
      return null;
    }

    return minutes;
  }

  let travelMinutes = 0;

  for (const [date, dailyStops] of days) {
    if (dailyStops.length === 0) {
      continue;
    }

    const window = dayWindows.get(date);
    let previousId = "origin";
    let previousFinish = window.startMinute;

    for (const stop of dailyStops) {
      const minutes = readTravel(previousId, stop.activityId);

      if (minutes !== null) {
        travelMinutes += minutes;

        if (stop.startMinute < previousFinish + minutes) {
          errors.push(
            `Activity ${stop.activityId} overlaps an activity or travel buffer.`,
          );
        }
      }

      previousId = stop.activityId;
      previousFinish = stop.endMinute;
    }

    const returnMinutes = readTravel(previousId, "origin");

    if (returnMinutes !== null) {
      travelMinutes += returnMinutes;

      if (previousFinish + returnMinutes > window.endMinute) {
        errors.push(`Return travel exceeds the planning window on ${date}.`);
      }
    }
  }

  return result(
    {
      totalCostCents,
      travelMinutes,
      availableMinutes,
    },
    selected,
  );
}

module.exports = { validatePlan };