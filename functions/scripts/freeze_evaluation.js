const fs = require("node:fs");
const path = require("node:path");
const { createHash } = require("node:crypto");

const {
  validateIndependently,
} = require("../evaluation/independent_validator");

const {
  buildExhaustiveReference,
} = require("../evaluation/exhaustive_reference");

const REFERENCE_TIME = "2026-12-09T12:00:00.000Z";
const DATE = "2026-12-10";

const CATEGORIES = [
  "Food", "Culture", "Nature", "Shopping", "Entertainment",
];

const directory = path.resolve(
  __dirname,
  "../../evaluation",
);

const output = path.join(
  directory,
  "scenarios.json",
);

if (fs.existsSync(output)) {
  throw new Error(
    "Frozen scenarios already exist. Refusing to overwrite them.",
  );
}

function base(count = 5, dates = [DATE]) {
  const candidates = Array.from(
    { length: count },
    (_, index) => ({
      id: `activity_${index}`,
      title: `Synthetic activity ${index}`,
      category: CATEGORIES[index % CATEGORIES.length],
      durationMinutes: 45 + 10 * (index % 3),
      estimatedCostCents: 500 * (index + 1),
      available: true,
      stepFree: true,
      outdoors: index % CATEGORIES.length === 2,
      seasonMonths: [12],
      verifiedAt: "2026-12-08T12:00:00.000Z",
      sourceUrl: null,
      openingWindows: dates.map((date) => ({
        date,
        startMinute: 540,
        endMinute: 1020,
      })),
      weatherByDate: Object.fromEntries(
        dates.map((date) => [
          date,
          {
            status: "available",
            precipitationProbabilityPercent: 20,
          },
        ]),
      ),
    }),
  );

  const ids = [
    "origin",
    ...candidates.map((candidate) => candidate.id),
  ];

  return {
    trip: {
      startDate: dates[0],
      endDate: dates[dates.length - 1],
      timezone: "America/New_York",
      budgetCents: 6000,
      requiredActivityIds: [],
      dayWindows: dates.map((date) => ({
        date,
        startMinute: 540,
        endMinute: 1020,
      })),
    },
    candidates,
    members: [
      {
        interests: ["Food", "Nature"],
        requiresStepFree: false,
      },
      {
        interests: ["Culture", "Shopping"],
        requiresStepFree: false,
      },
    ],
    travelTimes: Object.fromEntries(
      ids.map((from, i) => [
        from,
        Object.fromEntries(
          ids.map((to, j) => [
            to,
            from === to ? 0 : 5 + (i * 3 + j * 7) % 11,
          ]),
        ),
      ]),
    ),
    provenance: {
      mode: "synthetic-evaluation",
      generatedAt: REFERENCE_TIME,
      disclosure:
        "Synthetic prices, openings, access, weather, and travel. " +
        "No live venue or forecast claims.",
    },
  };
}

const cases = [];

function add(
  split,
  label,
  group,
  mutate = () => {},
  options = {},
) {
  const input = base(
    options.count ?? 5,
    options.dates ?? [DATE],
  );

  mutate(input);

  const expectedFeasible = options.feasible !== false;
  const reference = buildExhaustiveReference(input);

  let witness = reference.status === "optimal"
    ? reference.stops
    : null;

  if (expectedFeasible &&
      !witness &&
      reference.status === "unsupported") {
    for (const activity of input.candidates) {
      const window = input.trip.dayWindows[0];

      const proposed = [{
        activityId: activity.id,
        date: window.date,
        startMinute:
          window.startMinute +
          input.travelTimes.origin[activity.id],
      }];

      if (validateIndependently(input, proposed).valid) {
        witness = proposed;
        break;
      }
    }
  }

  if (expectedFeasible && !witness) {
    throw new Error(
      `No verified witness for ${label}.`,
    );
  }

  if (!expectedFeasible &&
      reference.status !== "infeasible") {
    throw new Error(
      `Infeasibility was not established for ${label}.`,
    );
  }

  cases.push({
    id: `${split}_${
      String(
        cases.filter((entry) => entry.split === split).length + 1,
      ).padStart(2, "0")
    }`,
    split,
    label,
    group,
    referenceTime: REFERENCE_TIME,
    searchBudgetMs: options.searchBudgetMs ?? 2000,
    expected: {
      feasible: expectedFeasible,
      witness: witness ?? [],
    },
    input,
  });
}

add("development", "Ordinary group", "ordinary");

add("development", "Free activities", "budget", (x) => {
  x.trip.budgetCents = 0;
  x.candidates.forEach((a) => {
    a.estimatedCostCents = 0;
  });
});

add("development", "Required activity", "required", (x) => {
  x.trip.requiredActivityIds = ["activity_2"];
});

add("development", "Neutral interests", "missing", (x) => {
  x.members[0].interests = [];
});

add("development", "Unknown preferences", "missing", (x) => {
  x.members[0] = {
    interests: null,
    requiresStepFree: null,
  };
});

add(
  "development",
  "Two days",
  "dates",
  () => {},
  { dates: [DATE, "2026-12-11"] },
);

add(
  "development",
  "Opening and season bounds",
  "hours",
  (x) => {
    x.candidates[0].openingWindows[0].startMinute = 900;
    x.candidates[1].seasonMonths = [6];
  },
);

add(
  "development",
  "Confirmed accessibility",
  "access",
  (x) => {
    x.members[0].requiresStepFree = true;
    x.candidates[0].stepFree = null;
  },
);

add("heldout", "Ordinary pair", "ordinary", (x) => {
  x.trip.budgetCents = 5750;
  x.candidates[0].durationMinutes = 50;
});

add(
  "heldout",
  "Ordinary four travelers",
  "ordinary",
  (x) => {
    x.members.push(
      {
        interests: ["Entertainment"],
        requiresStepFree: false,
      },
      {
        interests: ["Food"],
        requiresStepFree: false,
      },
    );
  },
);

add(
  "heldout",
  "Two required stops",
  "ordinary",
  (x) => {
    x.trip.requiredActivityIds = [
      "activity_0",
      "activity_1",
    ];
  },
);

add(
  "heldout",
  "Two-day ordinary trip",
  "ordinary",
  (x) => {
    x.trip.budgetCents = 4300;
    x.trip.dayWindows[1].endMinute = 930;
  },
  { dates: [DATE, "2026-12-11"] },
);

add(
  "heldout",
  "Optional closure",
  "disruption",
  (x) => {
    x.candidates[0].available = false;
  },
);

add(
  "heldout",
  "Price increase",
  "disruption",
  (x) => {
    x.candidates[1].estimatedCostCents = 5000;
  },
);

add(
  "heldout",
  "Heavy rain",
  "disruption",
  (x) => {
    x.candidates.forEach((a) => {
      a.weatherByDate[DATE]
        .precipitationProbabilityPercent = 80;
    });
  },
);

add(
  "heldout",
  "Unknown required access",
  "infeasible",
  (x) => {
    x.members[0].requiresStepFree = true;
    x.candidates.forEach((a) => {
      a.stepFree = null;
    });
  },
  { feasible: false },
);

add(
  "heldout",
  "Required closed activity",
  "infeasible",
  (x) => {
    x.trip.requiredActivityIds = ["activity_0"];
    x.candidates[0].available = false;
  },
  { feasible: false },
);

add(
  "heldout",
  "No affordable activity",
  "infeasible",
  (x) => {
    x.trip.budgetCents = 0;
  },
  { feasible: false },
);

add(
  "heldout",
  "Missing forecast",
  "uncertainty",
  (x) => {
    x.candidates.forEach((a) => {
      a.weatherByDate[DATE] = {
        status: "unknown",
        precipitationProbabilityPercent: null,
      };
    });
  },
);

add(
  "heldout",
  "Stale catalog",
  "uncertainty",
  (x) => {
    x.candidates.forEach((a) => {
      a.verifiedAt = "2026-09-01T00:00:00.000Z";
    });
  },
);

add(
  "heldout",
  "Tight search budget",
  "uncertainty",
  (x) => {
    x.candidates.forEach((a) => {
      a.durationMinutes = 20;
    });
  },
  {
    count: 12,
    searchBudgetMs: 1,
  },
);

add(
  "heldout",
  "Three conflicting preferences",
  "fairness",
  (x) => {
    x.trip.dayWindows[0].endMinute = 720;

    x.candidates.forEach((a) => {
      a.durationMinutes = 80;
    });

    x.members = ["Food", "Nature", "Shopping"].map(
      (category) => ({
        interests: [category],
        requiresStepFree: false,
      }),
    );
  },
);

add(
  "heldout",
  "Four conflicting preferences",
  "fairness",
  (x) => {
    x.trip.dayWindows[0].endMinute = 800;

    x.candidates.forEach((a) => {
      a.durationMinutes = 80;
    });

    x.members = [
      "Food", "Culture", "Shopping", "Entertainment",
    ].map((category) => ({
      interests: [category],
      requiresStepFree: false,
    }));
  },
);

add(
  "heldout",
  "Fairness with missing preferences",
  "fairness",
  (x) => {
    x.trip.dayWindows[0].endMinute = 720;

    x.members.push(
      {
        interests: null,
        requiresStepFree: null,
      },
      {
        interests: [],
        requiresStepFree: false,
      },
    );
  },
);

if (new Set(
  cases.map((entry) => JSON.stringify(entry.input)),
).size !== 24) {
  throw new Error(
    "Duplicate scenario inputs would compromise the split.",
  );
}

const payload = {
  schemaVersion: 1,
  frozenAt: new Date().toISOString(),
  disclosure:
    "Frozen after initial planner implementation and before this " +
    "evaluation; no earlier freeze date is claimed. Held-out cases " +
    "must not be used for tuning.",
  developmentCount: 8,
  heldoutCount: 16,
  cases,
};

fs.mkdirSync(directory, { recursive: true });

const encoded =
  JSON.stringify(payload, null, 2) + "\n";

fs.writeFileSync(output, encoded, { flag: "wx" });

console.log(
  `Frozen ${cases.length} cases: ${output}`,
);

console.log(
  `SHA-256: ${
    createHash("sha256").update(encoded).digest("hex")
  }`,
);