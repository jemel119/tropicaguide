const { CATEGORIES } = require("./scoring");

const DAY_MS = 86400000;

const DEMO_ORIGIN = Object.freeze({
  label: "Approximate Ponce City Market meeting point",
  latitude: 33.7727,
  longitude: -84.3655,
});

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

function validCoordinates(point) {
  return point &&
    Number.isFinite(point.latitude) &&
    Number.isFinite(point.longitude) &&
    point.latitude >= -90 &&
    point.latitude <= 90 &&
    point.longitude >= -180 &&
    point.longitude <= 180;
}

function distanceKm(first, second) {
  const radians = (degrees) => degrees * Math.PI / 180;
  const latitudeDifference = radians(
    second.latitude - first.latitude,
  );
  const longitudeDifference = radians(
    second.longitude - first.longitude,
  );

  const value =
    Math.sin(latitudeDifference / 2) ** 2 +
    Math.cos(radians(first.latitude)) *
    Math.cos(radians(second.latitude)) *
    Math.sin(longitudeDifference / 2) ** 2;

  return 6371 * 2 * Math.atan2(
    Math.sqrt(Math.min(1, Math.max(0, value))),
    Math.sqrt(Math.max(0, 1 - value)),
  );
}

function verificationDate(value) {
  let date = null;

  if (value instanceof Date) {
    date = value;
  } else if (typeof value === "string") {
    date = new Date(value);
  } else if (value && typeof value.toDate === "function") {
    date = value.toDate();
  }

  return date instanceof Date && !Number.isNaN(date.getTime())
    ? date.toISOString()
    : null;
}

function buildPlanningInput({
  trip,
  catalog,
  memberRecords,
  options = {},
  now = new Date(),
}) {
  if (options.mode !== "simulated") {
    throw new TypeError(
      "Explicitly select simulated planning data. " +
      "Live opening hours and routing are not implemented.",
    );
  }

  if (!(now instanceof Date) || Number.isNaN(now.getTime())) {
    throw new TypeError("The planning reference time is invalid.");
  }

  const start = calendarDate(trip?.startDate);
  const end = calendarDate(trip?.endDate);

  if (!trip ||
      trip.destinationId !== "atlanta" ||
      trip.timezone !== "America/New_York" ||
      !start ||
      !end ||
      end < start ||
      (end.getTime() - start.getTime()) / DAY_MS + 1 > 3 ||
      !Number.isSafeInteger(trip.budgetCents) ||
      trip.budgetCents < 0 ||
      !Array.isArray(trip.memberIds) ||
      trip.memberIds.length < 1 ||
      trip.memberIds.length > 4 ||
      trip.memberIds.some((uid) => !validId(uid)) ||
      new Set(trip.memberIds).size !== trip.memberIds.length) {
    throw new TypeError("The trip contains invalid planning information.");
  }

  if (!Array.isArray(catalog) ||
      catalog.length < 1 ||
      catalog.length > 12 ||
      !Array.isArray(memberRecords) ||
      memberRecords.length > 4) {
    throw new TypeError(
      "Supply one to 12 catalog activities and up to four member records.",
    );
  }

  const startMinute = options.startMinute ?? 540;
  const endMinute = options.endMinute ?? 1020;

  if (!Number.isInteger(startMinute) ||
      !Number.isInteger(endMinute) ||
      startMinute < 0 ||
      endMinute > 1440 ||
      startMinute >= endMinute) {
    throw new TypeError("Choose a valid daily planning window.");
  }

  const requiredActivityIds = options.requiredActivityIds ?? [];
  const unavailableActivityIds = options.unavailableActivityIds ?? [];
  const costOverrides = options.costOverridesCents ?? {};

  for (const ids of [requiredActivityIds, unavailableActivityIds]) {
    if (!Array.isArray(ids) ||
        ids.length > 12 ||
        ids.some((id) => !validId(id)) ||
        new Set(ids).size !== ids.length) {
      throw new TypeError("Activity constraint IDs are invalid.");
    }
  }

  if (requiredActivityIds.length > 8) {
    throw new TypeError("At most eight activities can be required.");
  }

  if (!costOverrides ||
      typeof costOverrides !== "object" ||
      Array.isArray(costOverrides)) {
    throw new TypeError("Cost overrides must be an activity-to-cents map.");
  }

  const dates = [];

  for (let time = start.getTime(); time <= end.getTime(); time += DAY_MS) {
    dates.push(new Date(time).toISOString().slice(0, 10));
  }

  const seenActivities = new Set();

  const candidates = catalog.map((activity) => {
    if (!activity ||
        !validId(activity.id) ||
        activity.id === "origin" ||
        seenActivities.has(activity.id) ||
        activity.destinationId !== "atlanta" ||
        typeof activity.title !== "string" ||
        activity.title.trim().length < 1 ||
        activity.title.length > 120 ||
        !CATEGORIES.includes(activity.category) ||
        !validCoordinates(activity) ||
        !Number.isSafeInteger(activity.estimatedCostCents) ||
        activity.estimatedCostCents < 0 ||
        !Number.isInteger(activity.durationMinutes) ||
        activity.durationMinutes < 1 ||
        activity.durationMinutes > 1440 ||
        typeof activity.available !== "boolean" ||
        (activity.stepFree !== null &&
          typeof activity.stepFree !== "boolean")) {
      throw new TypeError("The catalog contains invalid planning information.");
    }

    seenActivities.add(activity.id);

    const cost = Object.hasOwn(costOverrides, activity.id)
      ? costOverrides[activity.id]
      : activity.estimatedCostCents;

    if (!Number.isSafeInteger(cost) || cost < 0) {
      throw new TypeError("A simulated activity cost is invalid.");
    }

    return {
      id: activity.id,
      title: activity.title,
      category: activity.category,
      estimatedCostCents: cost,
      durationMinutes: activity.durationMinutes,
      stepFree: activity.stepFree,
      available: activity.available &&
        !unavailableActivityIds.includes(activity.id),
      latitude: activity.latitude,
      longitude: activity.longitude,
      verifiedAt: verificationDate(activity.verifiedAt),
      sourceUrl: activity.sourceUrl ?? null,
      seasonMonths: null,
      openingWindows: dates.map((date) => ({
        date,
        startMinute: 540,
        endMinute: 1020,
      })),
    };
  });

  for (const id of [
    ...requiredActivityIds,
    ...unavailableActivityIds,
    ...Object.keys(costOverrides),
  ]) {
    if (!seenActivities.has(id)) {
      throw new TypeError(`Activity constraint references unknown ID ${id}.`);
    }
  }

  const byMemberId = new Map();

  for (const member of memberRecords) {
    if (!member ||
        !validId(member.uid) ||
        byMemberId.has(member.uid)) {
      throw new TypeError("Member records must have valid unique IDs.");
    }

    byMemberId.set(member.uid, member);
  }

  const members = trip.memberIds.map((uid) => {
    const member = byMemberId.get(uid);

    if (!member ||
        member.invitationStatus !== "accepted" ||
        !["owner", "editor", "viewer"].includes(member.role)) {
      throw new TypeError("An accepted trip member record is missing.");
    }

    const preferences = member.planningPreferences;

    if (preferences == null) {
      return {
        interests: null,
        requiresStepFree: null,
      };
    }

    if (!Array.isArray(preferences.interests) ||
        preferences.interests.some(
          (category) => !CATEGORIES.includes(category),
        ) ||
        typeof preferences.requiresStepFree !== "boolean") {
      throw new TypeError("Shared member preferences are invalid.");
    }

    return {
      interests: [...new Set(preferences.interests)],
      requiresStepFree: preferences.requiresStepFree,
    };
  });

  const points = [
    { id: "origin", ...DEMO_ORIGIN },
    ...candidates,
  ];

  const travelTimes = {};

  for (const from of points) {
    travelTimes[from.id] = {};

    for (const to of points) {
      travelTimes[from.id][to.id] = from.id === to.id
        ? 0
        : Math.ceil(distanceKm(from, to) / 4 * 60) + 5;
    }
  }

  return {
    trip: {
      startDate: trip.startDate,
      endDate: trip.endDate,
      timezone: trip.timezone,
      budgetCents: trip.budgetCents,
      requiredActivityIds: [...requiredActivityIds],
      dayWindows: dates.map((date) => ({
        date,
        startMinute,
        endMinute,
      })),
    },
    candidates,
    members,
    travelTimes,
    provenance: {
      mode: "simulated",
      generatedAt: now.toISOString(),
      origin: { ...DEMO_ORIGIN },
      openingWindows:
        "Simulated 09:00–17:00 windows on each trip date; " +
        "not verified venue opening hours.",
      travelTimes:
        "Simulated straight-line distance at 4 km/h plus " +
        "a five-minute buffer per leg. Not actual walking routes.",
      availability:
        "Catalog availability with explicitly requested simulated closures; " +
        "not live booking availability.",
      costOverridesCents: { ...costOverrides },
      unavailableActivityIds: [...unavailableActivityIds],
      warnings: [
        "Route barriers, gradients, traffic, and accessible routing " +
        "are not modeled.",
        "Map pins and durations are planning estimates.",
        "Weather adaptation is not included in this snapshot yet.",
        "Member names, account IDs, contact details, and photos " +
        "are excluded from planner inputs.",
      ],
    },
  };
}

module.exports = { buildPlanningInput };