const INTERESTS = Object.freeze([
  "Food",
  "Culture",
  "Nature",
  "Shopping",
  "Entertainment",
]);

function consentedPlanningPreferences(data) {
  if (!data || data.sharePlanningPreferences !== true) {
    return null;
  }

  if (!Array.isArray(data.interests) ||
      data.interests.length > INTERESTS.length ||
      data.interests.some((value) => !INTERESTS.includes(value)) ||
      new Set(data.interests).size !== data.interests.length ||
      typeof data.requiresStepFree !== "boolean" ||
      !Number.isSafeInteger(data.revision) ||
      data.revision < 1 ||
      (
        data.dailyBudgetCents !== null &&
        (
          !Number.isSafeInteger(data.dailyBudgetCents) ||
          data.dailyBudgetCents < 0
        )
      )) {
    throw new TypeError(
      "A consenting traveler's planning preferences are invalid. " +
      "Ask them to save their profile again.",
    );
  }

  return {
    interests: [...data.interests].sort(),
    dailyBudgetCents: data.dailyBudgetCents,
    requiresStepFree: data.requiresStepFree,
  };
}

module.exports = { consentedPlanningPreferences };