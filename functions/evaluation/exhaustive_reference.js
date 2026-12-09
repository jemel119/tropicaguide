const { performance } = require("node:perf_hooks");

const {
  validateIndependently,
} = require("./independent_validator");

function buildExhaustiveReference(
  input,
  { maximumStates = 1000000 } = {},
) {
  if (!Array.isArray(input?.candidates) ||
      input.candidates.length > 7) {
    return {
      status: "unsupported",
      reason: "Reference supports at most seven candidates.",
    };
  }

  const started = performance.now();

  const catalog = new Map(
    input.candidates.map((activity) => [
      activity.id,
      activity,
    ]),
  );

  const windows = [
    ...(input.trip?.dayWindows ?? []),
  ].sort((a, b) => a.date.localeCompare(b.date));

  const visited = new Set();

  let best = null;
  let complete = true;

  function visit(stops) {
    const key = JSON.stringify(stops);

    if (visited.has(key)) {
      return;
    }

    if (visited.size >= maximumStates) {
      complete = false;
      return;
    }

    visited.add(key);

    if (stops.length) {
      const checked = validateIndependently(
        input,
        stops,
      );

      if (checked.valid &&
          (
            !best ||
            checked.metrics.objective >
              best.metrics.objective + 1e-12 ||
            (
              Math.abs(
                checked.metrics.objective -
                best.metrics.objective,
              ) <= 1e-12 &&
              key < best.key
            )
          )) {
        best = {
          stops,
          metrics: checked.metrics,
          key,
        };
      }
    }

    if (stops.length >= 8 || !complete) {
      return;
    }

    const used = new Set(
      stops.map((stop) => stop.activityId),
    );

    for (const activity of input.candidates) {
      if (used.has(activity.id) ||
          activity.available !== true) {
        continue;
      }

      for (const day of windows) {
        if (stops.length &&
            day.date < stops[stops.length - 1].date) {
          continue;
        }

        const daily = stops.filter(
          (stop) => stop.date === day.date,
        );

        const previous = daily[daily.length - 1];
        const previousId =
          previous?.activityId ?? "origin";

        const previousFinish = previous
          ? previous.startMinute +
            catalog.get(previous.activityId).durationMinutes
          : day.startMinute;

        const travel =
          input.travelTimes?.[previousId]?.[activity.id];

        if (!Number.isInteger(travel) ||
            travel < 0 ||
            travel > 1440) {
          continue;
        }

        for (const opening of
          activity.openingWindows ?? []) {
          if (opening.date !== day.date) {
            continue;
          }

          const startMinute = Math.max(
            day.startMinute,
            opening.startMinute,
            previousFinish + travel,
          );

          if (startMinute + activity.durationMinutes >
              Math.min(day.endMinute, opening.endMinute)) {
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

          if (validateIndependently(
            input,
            proposed,
            { partial: true },
          ).valid) {
            visit(proposed);
          }

          if (!complete) {
            return;
          }
        }
      }
    }
  }

  visit([]);

  return {
    status: !complete
      ? "incomplete"
      : best
        ? "optimal"
        : "infeasible",
    stops: best?.stops ?? [],
    metrics: best?.metrics ?? null,
    visitedStates: visited.size,
    elapsedMs: performance.now() - started,
    searchSpace:
      "All activity orders and day assignments with earliest " +
      "feasible starts in each opening window; static durations, " +
      "costs, travel, and day-based weather.",
  };
}

module.exports = { buildExhaustiveReference };