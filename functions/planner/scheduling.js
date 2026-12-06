const { validatePlan } = require("./constraints");

function travelMinutesBetween(matrix, from, to) {
  if (!matrix ||
      typeof matrix !== "object" ||
      !Object.hasOwn(matrix, from)) {
    return null;
  }

  const row = matrix[from];

  if (!row ||
      typeof row !== "object" ||
      !Object.hasOwn(row, to)) {
    return null;
  }

  const minutes = row[to];

  return Number.isInteger(minutes) && minutes >= 0 && minutes <= 1440
    ? minutes
    : null;
}

function findAppendOptions(input, stops, activity, now) {
  if (!input?.trip ||
      !Array.isArray(input.trip.dayWindows) ||
      input.trip.dayWindows.length < 1 ||
      input.trip.dayWindows.length > 3 ||
      !Array.isArray(stops) ||
      stops.length >= 8 ||
      !activity ||
      typeof activity.id !== "string" ||
      activity.available !== true ||
      !Number.isInteger(activity.durationMinutes) ||
      activity.durationMinutes < 1 ||
      activity.durationMinutes > 1440 ||
      !Array.isArray(activity.openingWindows) ||
      stops.some((stop) => stop.activityId === activity.id)) {
    return [];
  }

  const candidates = Array.isArray(input.candidates)
    ? input.candidates
    : [];

  const byId = new Map(
    candidates
      .filter((candidate) => candidate && typeof candidate.id === "string")
      .map((candidate) => [candidate.id, candidate]),
  );

  const dayWindows = [...input.trip.dayWindows]
    .filter(
      (window) => window &&
        typeof window.date === "string" &&
        Number.isInteger(window.startMinute) &&
        Number.isInteger(window.endMinute) &&
        window.startMinute >= 0 &&
        window.endMinute <= 1440 &&
        window.startMinute < window.endMinute,
    )
    .sort((first, second) => first.date.localeCompare(second.date));

  const options = [];
  const seen = new Set();
  const lastDate = stops.length === 0
    ? null
    : stops[stops.length - 1].date;

  for (const day of dayWindows) {
    if (lastDate !== null && day.date < lastDate) {
      continue;
    }

    const dailyStops = stops.filter((stop) => stop.date === day.date);
    const previous = dailyStops.length === 0
      ? null
      : dailyStops[dailyStops.length - 1];

    let previousId = "origin";
    let previousFinish = day.startMinute;

    if (previous) {
      const previousActivity = byId.get(previous.activityId);

      if (!previousActivity ||
          !Number.isInteger(previousActivity.durationMinutes) ||
          !Number.isInteger(previous.startMinute)) {
        continue;
      }

      previousId = previous.activityId;
      previousFinish =
        previous.startMinute + previousActivity.durationMinutes;
    }

    const travel = travelMinutesBetween(
      input.travelTimes,
      previousId,
      activity.id,
    );

    if (travel === null) {
      continue;
    }

    const openings = activity.openingWindows
      .filter(
        (window) => window &&
          window.date === day.date &&
          Number.isInteger(window.startMinute) &&
          Number.isInteger(window.endMinute) &&
          window.startMinute >= 0 &&
          window.endMinute <= 1440 &&
          window.startMinute < window.endMinute,
      )
      .sort((first, second) =>
        first.startMinute - second.startMinute ||
        first.endMinute - second.endMinute,
      );

    for (const opening of openings) {
      const startMinute = Math.max(
        day.startMinute,
        opening.startMinute,
        previousFinish + travel,
      );

      const finish = startMinute + activity.durationMinutes;

      if (finish > opening.endMinute || finish > day.endMinute) {
        continue;
      }

      const proposed = [
        ...stops,
        {
          activityId: activity.id,
          date: day.date,
          startMinute,
        },
      ];

      // Partial plans may still be missing required activities.
      // The completed plan is checked against the original requirements.
      const validation = validatePlan(
        {
          ...input,
          trip: {
            ...input.trip,
            requiredActivityIds: [],
          },
          stops: proposed,
        },
        now,
      );

      if (!validation.feasible) {
        continue;
      }

      const key = JSON.stringify(proposed);

      if (!seen.has(key)) {
        seen.add(key);
        options.push({ stops: proposed, validation });
      }
    }
  }

  return options;
}

module.exports = {
  travelMinutesBetween,
  findAppendOptions,
};