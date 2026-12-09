const WEATHER_POLICY = Object.freeze({
  rainThresholdPercent: 60,
  maximumPenalty: 0.10,
});

function attachWeather(input, weather) {
  const dates = input.trip.dayWindows.map((window) => window.date);
  const suppliedDays = Array.isArray(weather?.days) ? weather.days : [];

  const checkedAt = typeof weather?.checkedAt === "string"
    ? new Date(weather.checkedAt)
    : null;

  const validTimestamp = checkedAt !== null &&
    !Number.isNaN(checkedAt.getTime());

  const days = dates.map((date) => {
    const supplied = suppliedDays.find((day) => day?.date === date);
    const probability = supplied?.precipitationProbabilityPercent;

    const validProbability = typeof probability === "number" &&
      Number.isFinite(probability) &&
      probability >= 0 &&
      probability <= 100;

    const status = validTimestamp &&
      validProbability &&
      ["available", "stale"].includes(supplied?.status)
      ? supplied.status
      : "unknown";

    return {
      date,
      status,
      precipitationProbabilityPercent:
        status === "unknown" ? null : probability,
    };
  });

  const availableCount = days.filter(
    (day) => day.status === "available",
  ).length;

  const status = availableCount === days.length
    ? "available"
    : availableCount > 0
      ? "partial"
      : days.some((day) => day.status === "stale")
        ? "stale"
        : "unknown";

  const normalized = {
    status,
    source: weather?.source === "Open-Meteo"
      ? "Open-Meteo"
      : "Unknown",
    sourceUrl: "https://open-meteo.com/en/docs",
    checkedAt: validTimestamp ? checkedAt.toISOString() : null,
    fromCache: weather?.fromCache === true,
    days,
    warnings: Array.isArray(weather?.warnings)
      ? weather.warnings.filter((warning) => typeof warning === "string")
      : ["Weather information is unavailable."],
  };

  const weatherByDate = Object.fromEntries(
    days.map((day) => [day.date, day]),
  );

  const candidates = input.candidates.map((activity) => {
    const confirmedClassification = typeof activity.outdoors === "boolean";

    return {
      ...activity,
      outdoors: confirmedClassification
        ? activity.outdoors
        : activity.category === "Nature"
          ? true
          : null,
      outdoorClassificationSource: confirmedClassification
        ? "catalog"
        : activity.category === "Nature"
          ? "category-assumption"
          : "unknown",
      weatherByDate,
    };
  });

  const existingWarnings = Array.isArray(input.provenance?.warnings)
    ? input.provenance.warnings.filter(
      (warning) =>
        warning !== "Weather adaptation is not included in this snapshot yet.",
    )
    : [];

  return {
    ...input,
    candidates,
    provenance: {
      ...input.provenance,
      weather: normalized,
      weatherPolicy: {
        ...WEATHER_POLICY,
        explanation:
          "Subtract up to 0.10 from the objective according to the " +
          "fraction of scheduled activities classified outdoors " +
          "with available precipitation probability of at least 60%.",
      },
      warnings: [
        ...existingWarnings,
        ...normalized.warnings,
        "Nature activities are assumed outdoors unless explicitly classified. " +
        "Other unclassified activities have unknown outdoor exposure.",
        "Unknown or stale weather receives no calculated rain penalty; " +
        "that does not mean dry weather is expected.",
      ],
    },
  };
}

module.exports = {
  WEATHER_POLICY,
  attachWeather,
};