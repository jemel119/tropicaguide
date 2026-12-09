const { WEATHER_POLICY } = require("./weather_policy");

const CATEGORIES = Object.freeze([
  "Food",
  "Culture",
  "Nature",
  "Shopping",
  "Entertainment",
]);

const WEIGHTS = Object.freeze({
  meanCoverage: 0.45,
  minimumCoverage: 0.25,
  budgetFraction: 0.15,
  travelFraction: 0.15,
});

function requireInteger(value, minimum, maximum, name) {
  if (!Number.isSafeInteger(value) ||
      value < minimum ||
      value > maximum) {
    throw new RangeError(
      `${name} must be a whole number from ${minimum} to ${maximum}.`,
    );
  }
}

function scorePlan({
  activities,
  members,
  budgetCents,
  availableMinutes,
  travelMinutes,
}) {
  if (!Array.isArray(activities) || activities.length > 8) {
    throw new TypeError("A plan must contain at most eight activities.");
  }

  if (!Array.isArray(members) ||
      members.length < 1 ||
      members.length > 4) {
    throw new TypeError("Supply planning inputs for one to four members.");
  }

  requireInteger(budgetCents, 0, Number.MAX_SAFE_INTEGER, "Budget");
  requireInteger(availableMinutes, 1, 4320, "Available minutes");
  requireInteger(travelMinutes, 0, availableMinutes, "Travel minutes");

  const activityIds = new Set();
  const representedCategories = new Set();
  const weatherAssessment = [];
  const warnings = [];

  let totalCostCents = 0;
  let rainyOutdoorCount = 0;

  for (const activity of activities) {
    if (!activity ||
        typeof activity.id !== "string" ||
        !/^[A-Za-z0-9_-]{1,128}$/.test(activity.id) ||
        !CATEGORIES.includes(activity.category)) {
      throw new TypeError("The plan contains an invalid activity.");
    }

    if (activityIds.has(activity.id)) {
      throw new TypeError("An activity cannot appear twice in one plan.");
    }

    requireInteger(
      activity.estimatedCostCents,
      0,
      Number.MAX_SAFE_INTEGER,
      "Activity cost",
    );

    if (activity.estimatedCostCents >
        Number.MAX_SAFE_INTEGER - totalCostCents) {
      throw new RangeError("The total activity cost is too large.");
    }

    activityIds.add(activity.id);
    representedCategories.add(activity.category);
    totalCostCents += activity.estimatedCostCents;

    const day = typeof activity.scheduledDate === "string"
      ? activity.weatherByDate?.[activity.scheduledDate]
      : null;

    const probability = day?.precipitationProbabilityPercent;

    const weatherAvailable = day?.status === "available" &&
      typeof probability === "number" &&
      Number.isFinite(probability) &&
      probability >= 0 &&
      probability <= 100;

    const penalized = activity.outdoors === true &&
      weatherAvailable &&
      probability >= WEATHER_POLICY.rainThresholdPercent;

    if (penalized) {
      rainyOutdoorCount += 1;
    }

    if (activity.outdoors === true && !weatherAvailable) {
      warnings.push(
        `Current weather is unknown or stale for activity ${activity.id}.`,
      );
    }

    if (typeof activity.outdoors !== "boolean") {
      warnings.push(
        `Outdoor exposure is unknown for activity ${activity.id}.`,
      );
    }

    if (activity.outdoorClassificationSource === "category-assumption") {
      warnings.push(
        `Activity ${activity.id} is assumed outdoors from its Nature category.`,
      );
    }

    weatherAssessment.push({
      activityId: activity.id,
      date: activity.scheduledDate ?? null,
      status: weatherAvailable
        ? "available"
        : day?.status === "stale"
          ? "stale"
          : "unknown",
      precipitationProbabilityPercent: weatherAvailable
        ? probability
        : null,
      outdoors: typeof activity.outdoors === "boolean"
        ? activity.outdoors
        : null,
      penalized,
    });
  }

  if (totalCostCents > budgetCents) {
    throw new RangeError("An over-budget plan cannot receive a score.");
  }

  const memberCoverage = members.map((member, index) => {
    if (!member ||
        !Object.hasOwn(member, "interests") ||
        (member.interests !== null &&
          !Array.isArray(member.interests))) {
      throw new TypeError(
        "Each member must supply an interests array or explicit null.",
      );
    }

    if (member.interests === null) {
      return {
        memberIndex: index,
        status: "unknown",
        coverage: null,
        matchedCategories: [],
        requestedCategoryCount: null,
      };
    }

    if (member.interests.some(
      (category) => !CATEGORIES.includes(category),
    )) {
      throw new TypeError("A member has an unsupported preference category.");
    }

    const interests = [...new Set(member.interests)];

    if (interests.length === 0) {
      return {
        memberIndex: index,
        status: "neutral",
        coverage: 0.5,
        matchedCategories: [],
        requestedCategoryCount: 0,
      };
    }

    const matchedCategories = interests.filter(
      (category) => representedCategories.has(category),
    );

    return {
      memberIndex: index,
      status: "known",
      coverage: matchedCategories.length / interests.length,
      matchedCategories,
      requestedCategoryCount: interests.length,
    };
  });

  const scoredCoverage = memberCoverage
    .filter((member) => member.coverage !== null)
    .map((member) => member.coverage);

  const unknownMemberCount = memberCoverage.filter(
    (member) => member.status === "unknown",
  ).length;

  const neutralMemberCount = memberCoverage.filter(
    (member) => member.status === "neutral",
  ).length;

  const meanCoverage = scoredCoverage.length === 0
    ? 0.5
    : scoredCoverage.reduce((sum, value) => sum + value, 0) /
      scoredCoverage.length;

  const minimumCoverage = scoredCoverage.length === 0
    ? 0.5
    : Math.min(...scoredCoverage);

  const maximumCoverage = scoredCoverage.length === 0
    ? 0.5
    : Math.max(...scoredCoverage);

  const budgetFraction = budgetCents === 0
    ? 0
    : totalCostCents / budgetCents;

  const travelFraction = travelMinutes / availableMinutes;

  const baseObjective =
    WEIGHTS.meanCoverage * meanCoverage +
    WEIGHTS.minimumCoverage * minimumCoverage -
    WEIGHTS.budgetFraction * budgetFraction -
    WEIGHTS.travelFraction * travelFraction;

  const rainExposureFraction = activities.length === 0
    ? 0
    : rainyOutdoorCount / activities.length;

  const weatherPenalty =
    WEATHER_POLICY.maximumPenalty * rainExposureFraction;

  const objective = baseObjective - weatherPenalty;

  if (unknownMemberCount > 0) {
    warnings.push(
      `${unknownMemberCount} member preference profile(s) are unavailable. ` +
      "Coverage and fairness do not represent those members.",
    );
  }

  if (neutralMemberCount > 0) {
    warnings.push(
      `${neutralMemberCount} member(s) selected no categories. ` +
      "Their coverage uses the disclosed neutral value of 0.5.",
    );
  }

  if (scoredCoverage.length === 0) {
    warnings.push(
      "No preference coverage can be measured. " +
      "Neutral scoring is a fallback, not evidence of group satisfaction.",
    );
  }

  return {
    objective,
    baseObjective,
    weatherPenalty,
    rainExposureFraction,
    rainyOutdoorCount,
    weatherAssessment,
    totalCostCents,
    travelMinutes,
    availableMinutes,
    meanCoverage,
    minimumCoverage,
    maximumCoverage,
    coverageGap: maximumCoverage - minimumCoverage,
    budgetFraction,
    travelFraction,
    memberCoverage,
    unknownMemberCount,
    neutralMemberCount,
    warnings: [...new Set(warnings)],
  };
}

module.exports = {
  CATEGORIES,
  WEIGHTS,
  scorePlan,
};