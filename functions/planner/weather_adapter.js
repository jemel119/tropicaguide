const SOURCE_URL = "https://open-meteo.com/en/docs";
const CACHE_MS = 30 * 60 * 1000;
const TIMEOUT_MS = 8000;
const DAY_MS = 86400000;

function validDate(value) {
  if (typeof value !== "string" ||
      !/^\d{4}-\d{2}-\d{2}$/.test(value) ||
      value.startsWith("0000")) {
    return false;
  }

  const parsed = new Date(`${value}T00:00:00.000Z`);

  return !Number.isNaN(parsed.getTime()) &&
    parsed.toISOString().slice(0, 10) === value;
}

function atlantaDate(now) {
  const parts = new Intl.DateTimeFormat("en-US", {
    timeZone: "America/New_York",
    year: "numeric",
    month: "2-digit",
    day: "2-digit",
  }).formatToParts(now);

  const values = Object.fromEntries(
    parts.map((part) => [part.type, part.value]),
  );

  return `${values.year}-${values.month}-${values.day}`;
}

function addDays(date, count) {
  const time = new Date(`${date}T00:00:00.000Z`).getTime();

  return new Date(time + count * DAY_MS).toISOString().slice(0, 10);
}

function createWeatherAdapter({
  fetchImpl = globalThis.fetch,
  clock = () => new Date(),
} = {}) {
  let cache = null;
  let refreshing = null;

  function readClock() {
    const now = clock();

    if (!(now instanceof Date) || Number.isNaN(now.getTime())) {
      throw new TypeError("The weather clock returned an invalid date.");
    }

    return now;
  }

  async function fetchForecast() {
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), TIMEOUT_MS);

    try {
      const url = new URL("https://api.open-meteo.com/v1/forecast");

      url.searchParams.set("latitude", "33.7490");
      url.searchParams.set("longitude", "-84.3880");
      url.searchParams.set("daily", "precipitation_probability_max");
      url.searchParams.set("timezone", "America/New_York");
      url.searchParams.set("forecast_days", "16");

      const response = await fetchImpl(url.toString(), {
        signal: controller.signal,
        redirect: "error",
        headers: {
          Accept: "application/json",
        },
      });

      if (!response.ok) {
        throw new Error("The forecast service returned an unsuccessful response.");
      }

      const body = await response.json();
      const dates = body.daily?.time;
      const probabilities = body.daily?.precipitation_probability_max;

      if (body.error ||
          body.timezone !== "America/New_York" ||
          body.daily_units?.precipitation_probability_max !== "%" ||
          !Array.isArray(dates) ||
          dates.length < 1 ||
          dates.length > 16 ||
          !Array.isArray(probabilities) ||
          probabilities.length !== dates.length) {
        throw new Error("The forecast response contains invalid information.");
      }

      const days = new Map();

      for (let index = 0; index < dates.length; index++) {
        const date = dates[index];
        const probability = probabilities[index];

        if (!validDate(date) ||
            days.has(date) ||
            (index > 0 && date <= dates[index - 1]) ||
            (probability !== null &&
              (typeof probability !== "number" ||
               !Number.isFinite(probability) ||
               probability < 0 ||
               probability > 100))) {
          throw new Error("The forecast contains an invalid daily value.");
        }

        days.set(date, probability);
      }

      const fetchedAt = readClock();

      cache = {
        fetchedAt,
        days,
      };

      return cache;
    } finally {
      clearTimeout(timer);
    }
  }

  async function refresh() {
    if (refreshing !== null) {
      return refreshing;
    }

    refreshing = fetchForecast();

    try {
      return await refreshing;
    } finally {
      refreshing = null;
    }
  }

  function projectForecast(
    dates,
    now,
    {
      fromCache,
      stale = false,
      failed = false,
    },
  ) {
    const today = atlantaDate(now);
    const lastDate = addDays(today, 15);

    const days = dates.map((date) => {
      if (date < today || date > lastDate) {
        return {
          date,
          status: "unknown",
          precipitationProbabilityPercent: null,
          reason: "The date is outside the supported forecast window.",
        };
      }

      const probability = cache?.days.get(date);

      if (typeof probability !== "number") {
        return {
          date,
          status: "unknown",
          precipitationProbabilityPercent: null,
          reason: failed
            ? "The weather service is unavailable."
            : "No precipitation probability was returned for this date.",
        };
      }

      return {
        date,
        status: stale ? "stale" : "available",
        precipitationProbabilityPercent: probability,
        reason: stale
          ? "This cached forecast is older than 30 minutes."
          : null,
      };
    });

    const availableCount = days.filter(
      (day) => day.status === "available",
    ).length;

    const staleCount = days.filter(
      (day) => day.status === "stale",
    ).length;

    const status = availableCount === days.length
      ? "available"
      : availableCount > 0
        ? "partial"
        : staleCount > 0
          ? "stale"
          : "unknown";

    const warnings = [];

    if (failed) {
      warnings.push(
        "The forecast request failed or timed out. " +
        "Weather must not be assumed dry.",
      );
    }

    if (staleCount > 0) {
      warnings.push(
        "Stale weather is displayed for context only. " +
        "Do not use it as a current forecast.",
      );
    }

    if (days.some((day) => day.status === "unknown")) {
      warnings.push(
        "Weather is unknown for one or more trip dates.",
      );
    }

    return {
      status,
      source: "Open-Meteo",
      sourceUrl: SOURCE_URL,
      timezone: "America/New_York",
      checkedAt: cache?.fetchedAt.toISOString() ?? null,
      fromCache,
      cacheScope: "function-instance",
      days,
      warnings,
    };
  }

  async function getForecast(dates) {
    if (!Array.isArray(dates) ||
        dates.length < 1 ||
        dates.length > 3 ||
        dates.some((date) => !validDate(date)) ||
        new Set(dates).size !== dates.length) {
      throw new TypeError("Supply one to three unique valid trip dates.");
    }

    const now = readClock();
    const today = atlantaDate(now);
    const lastDate = addDays(today, 15);

    if (dates.every((date) => date < today || date > lastDate)) {
      return projectForecast(dates, now, {
        fromCache: false,
      });
    }

    const age = cache === null
      ? null
      : now.getTime() - cache.fetchedAt.getTime();

    if (age !== null && age >= 0 && age < CACHE_MS) {
      return projectForecast(dates, now, {
        fromCache: true,
      });
    }

    try {
      await refresh();

      return projectForecast(dates, readClock(), {
        fromCache: false,
      });
    } catch (_) {
      const fallbackTime = readClock();
      const fallbackAge = cache === null
        ? null
        : fallbackTime.getTime() - cache.fetchedAt.getTime();

      if (fallbackAge !== null && fallbackAge < 0) {
        cache = null;
      }

      return projectForecast(dates, fallbackTime, {
        fromCache: cache !== null,
        stale: true,
        failed: true,
      });
    }
  }

  return { getForecast };
}

const defaultAdapter = createWeatherAdapter();

module.exports = {
  createWeatherAdapter,
  getAtlantaWeather: defaultAdapter.getForecast,
};