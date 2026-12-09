const CUSTOM_TRAVEL_MINUTES = 15;

function coordinates(activity) {
  return activity?.destinationId === "atlanta" &&
    Number.isFinite(activity.latitude) &&
    Number.isFinite(activity.longitude) &&
    Math.abs(activity.latitude) <= 90 &&
    Math.abs(activity.longitude) <= 180;
}

function travelMinutes(first, second, catalog) {
  const from = catalog.get(first.activityId);
  const to = catalog.get(second.activityId);

  if (!coordinates(from) || !coordinates(to)) {
    return CUSTOM_TRAVEL_MINUTES;
  }

  if (first.activityId === second.activityId) {
    return 0;
  }

  const radians = (degrees) => degrees * Math.PI / 180;
  const latitude = radians(to.latitude - from.latitude);
  const longitude = radians(to.longitude - from.longitude);

  const value = Math.sin(latitude / 2) ** 2 +
    Math.cos(radians(from.latitude)) *
    Math.cos(radians(to.latitude)) *
    Math.sin(longitude / 2) ** 2;

  const bounded = Math.max(0, Math.min(1, value));

  const distance = 6371 * 2 * Math.atan2(
    Math.sqrt(bounded),
    Math.sqrt(1 - bounded),
  );

  return Math.ceil(distance / 4 * 60) + 5;
}

function scheduleIssues(stops, catalog) {
  const ordered = [...stops].map(([id, stop]) => ({
    ...stop,
    id,
  }));

  ordered.sort((first, second) =>
    first.date.localeCompare(second.date) ||
    first.startMinute - second.startMinute ||
    first.id.localeCompare(second.id),
  );

  const issues = [];

  for (let index = 1; index < ordered.length; index++) {
    const previous = ordered[index - 1];
    const next = ordered[index];

    if (previous.date !== next.date) {
      continue;
    }

    const required = travelMinutes(previous, next, catalog);

    const gap = next.startMinute -
      (previous.startMinute + previous.durationMinutes);

    if (gap < required) {
      issues.push({
        key: JSON.stringify([
          previous.date,
          previous.id,
          next.id,
        ]),
        shortfall: required - gap,
        required,
        previousTitle: previous.title,
        nextTitle: next.title,
      });
    }
  }

  return issues;
}

function introducedScheduleError(
  previousStops,
  proposedStops,
  catalog,
) {
  const previousIssues = new Map(
    scheduleIssues(previousStops, catalog).map((issue) => [
      issue.key,
      issue.shortfall,
    ]),
  );

  const introduced = scheduleIssues(proposedStops, catalog).find(
    (issue) => !previousIssues.has(issue.key) ||
      issue.shortfall > previousIssues.get(issue.key),
  );

  if (!introduced) {
    return null;
  }

  return `Allow at least ${introduced.required} minutes of estimated ` +
    `travel between "${introduced.previousTitle}" and ` +
    `"${introduced.nextTitle}". Catalog travel uses simulated walking ` +
    "estimates; custom or missing locations use 15 minutes.";
}

module.exports = {
  CUSTOM_TRAVEL_MINUTES,
  travelMinutes,
  scheduleIssues,
  introducedScheduleError,
};