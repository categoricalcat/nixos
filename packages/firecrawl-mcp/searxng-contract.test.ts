import assert from "node:assert/strict";
import { test } from "node:test";
import { isDeepStrictEqual } from "node:util";

import { fromThrowable, Result } from "../ts-lib/outcome.ts";
import { mulberry32 } from "../ts-lib/test-support.ts";
import {
  encodePageno,
  encodeSearchQuery,
  encodeTimeoutLimit,
  type EngineInfo,
  normalizeLanguage,
  parseSearxEnvelopeBody,
  parseSearxngConfig,
  type SearxngListing,
  shouldRetryEnvelope,
  TIME_RANGES,
} from "./searxng-contract.ts";
import {
  fixtureCategories,
  fixtureConfig,
  fixtureEngines,
  fixtureEngineTable,
  searxBody,
} from "./test-support.ts";

const fixtureListing: SearxngListing = {
  categoryNames: new Set(fixtureCategories),
  engines: new Map(Object.entries(fixtureEngineTable)),
};

// --- example: contract units --------------------------------------------------

test("timeout_limit accepts 15 and rejects 0, 16, NaN, and infinities", () => {
  assert.equal(encodeTimeoutLimit(15), "15");

  for (const value of [0, -1, 16, 1e21, NaN, Infinity, -Infinity]) {
    assert.throws(
      () => encodeTimeoutLimit(value),
      /timeout_limit/,
      `timeout_limit ${value}`,
    );
  }
});

test("parseSearxngConfig reads the listing and rejects malformed ones", () => {
  assert.deepEqual(
    parseSearxngConfig(JSON.parse(fixtureConfig)),
    fixtureListing,
  );

  for (const malformed of [
    7,
    null,
    [],
    {},
    { categories: "general" },
    { categories: [7] },
    { categories: [], engines: ["brave"] },
    { categories: [], engines: [{ name: "" }] },
    { categories: [], engines: [{ name: "brave" }] },
    {
      categories: [],
      engines: [
        {
          categories: ["general"],
          enabled: true,
          name: "brave",
          paging: "yes",
          shortcut: "br",
          time_range_support: true,
        },
      ],
    },
    {
      categories: [],
      engines: [
        {
          categories: "general",
          enabled: true,
          name: "brave",
          paging: true,
          shortcut: "br",
          time_range_support: true,
        },
      ],
    },
    {
      categories: [],
      engines: [
        {
          categories: ["general"],
          enabled: true,
          name: "brave",
          paging: true,
          shortcut: "",
          time_range_support: true,
        },
      ],
    },
  ]) {
    assert.throws(
      () => parseSearxngConfig(malformed),
      /searxng config/,
      JSON.stringify(malformed),
    );
  }
});

test("envelope guards classify payload and transient failures", () => {
  const pluginOnly = parseSearxEnvelopeBody(
    searxBody({
      answers: [{ answer: "x" }],
      unresponsive_engines: [["brave", "timeout"]],
    }),
  );

  const transient = parseSearxEnvelopeBody(
    searxBody({ unresponsive_engines: [["brave", "timeout"]] }),
  );

  const nonTransient = parseSearxEnvelopeBody(
    searxBody({ unresponsive_engines: [["brave", "HTTP error 500"]] }),
  );

  const withResults = parseSearxEnvelopeBody(searxBody({ results: [{}] }));
  assert.equal(pluginOnly.hasPayload, true);
  assert.equal(shouldRetryEnvelope(pluginOnly), false);
  assert.equal(shouldRetryEnvelope(transient), true);
  assert.equal(shouldRetryEnvelope(nonTransient), false);
  assert.equal(shouldRetryEnvelope(withResults), false);

  for (const malformed of [
    "",
    "nope",
    "[1]",
    "5",
    '{"results": 5}',
    '{"answers": 5}',
  ]) {
    assert.throws(
      () => parseSearxEnvelopeBody(malformed),
      /malformed searxng response/,
      malformed,
    );
  }
});

// Every unresponsive_engines reason the locked SearXNG emits
// (searx/webutils.py exception_classname_to_text), with its retry verdict.
const ENGINE_ERROR_VERDICTS: [string, boolean][] = [
  ["timeout", true],
  ["CAPTCHA", true],
  ["too many requests", true],
  ["access denied", true],
  ["proxy error", true],
  ["HTTP connection error", true],
  ["network error", true],
  ["HTTP protocol error", true],
  ["Suspended: too many requests", true],
  ["HTTP error", false],
  ["parsing error", false],
  ["server API error", false],
  ["SSL error: certificate validation has failed", false],
  ["unexpected crash", false],
];

test("the retry verdict covers every SearXNG engine error text", () => {
  const wrong = ENGINE_ERROR_VERDICTS.filter(
    ([reason, transient]) =>
      shouldRetryEnvelope({
        hasPayload: false,
        unresponsiveEngines: [["brave", reason]],
      }) !== transient,
  );

  assert.deepEqual(wrong, []);
});

const GUARD_ERROR = /would make SearXNG skip every selected engine/;

test("the engine-drop guard rejects exactly the requests SearXNG would answer empty", () => {
  const rejected: [Record<string, unknown>, RegExp][] = [
    [{ categories: ["it"], time_range: "year" }, /time_range .*\(github\)/],
    [{ engines: ["wikipedia"], pageno: 2 }, /pageno .*\(wikipedia\)/],
    // google scholar is disabled, so the category contributes arxiv alone.
    [{ categories: ["science"], time_range: "day" }, /\(arxiv\)/],
    // books has no enabled engines, so SearXNG falls back to disabled ones.
    [{ categories: ["books"], time_range: "year" }, /\(openlibrary\)/],
    // Unknown `!tokens`, bare `!`, and external `!!` bangs do not change selection.
    [
      { categories: ["it"], query: "!notabang nix", time_range: "year" },
      /\(github\)/,
    ],
    [
      { categories: ["it"], query: "!!gh nix", time_range: "year" },
      /\(github\)/,
    ],
    [{ categories: ["it"], query: "! nix", time_range: "year" }, /\(github\)/],
    [
      { engines: ["arxiv", "wikinews"], pageno: 2, time_range: "day" },
      /time_range and pageno .*\(arxiv, wikinews\)/,
    ],
  ];

  for (const [overrides, match] of rejected) {
    assert.throws(
      () => encodeSearchQuery({ query: "q", ...overrides }, fixtureListing),
      (error: unknown) =>
        error instanceof Error &&
        GUARD_ERROR.test(error.message) &&
        match.test(error.message),
      JSON.stringify(overrides),
    );
  }

  const accepted: [Record<string, unknown>, null | SearxngListing][] = [
    [{ categories: ["general"], time_range: "year" }, fixtureListing],
    [{ categories: ["news"], pageno: 2, time_range: "day" }, fixtureListing],
    [{ categories: ["books"], pageno: 2 }, fixtureListing],
    // An explicitly named engine runs even when disabled.
    [{ engines: ["google scholar"], time_range: "day" }, fixtureListing],
    [
      { categories: ["it"], engines: ["brave"], time_range: "year" },
      fixtureListing,
    ],
    // A matching shortcut, engine name, or category bang picks its own engines.
    [
      { categories: ["it"], query: "!gh nix", time_range: "year" },
      fixtureListing,
    ],
    [
      { categories: ["it"], query: "!google-scholar nix", time_range: "year" },
      fixtureListing,
    ],
    [
      { categories: ["it"], query: "!news nix", time_range: "year" },
      fixtureListing,
    ],
    [{ time_range: "year" }, fixtureListing],
    [{ categories: ["it"], time_range: "year" }, null],
  ];

  for (const [overrides, listing] of accepted) {
    assert.doesNotThrow(
      () => encodeSearchQuery({ query: "q", ...overrides }, listing),
      JSON.stringify(overrides),
    );
  }
});

// --- seeded properties ------------------------------------------------------

const SEED = 0x20_26_11_20;
const CASES = 200;

const assertNoFailures = (failures: string[]) => {
  assert.deepEqual(
    failures,
    [],
    `failing cases (seed ${SEED}, ${CASES} cases): ${JSON.stringify(failures)}`,
  );
};

const LETTERS = "abcdefghijklmnopqrstuvwxyz";

const randomLetter = (random: () => number) =>
  LETTERS[Math.floor(random() * LETTERS.length)] ?? "a";

const randomLocale = (random: () => number): string => {
  let code = randomLetter(random) + randomLetter(random);
  if (random() < 0.5) code += randomLetter(random);

  if (random() < 0.6) {
    const region = random() < 0.5 ? "US" : "br";
    code += (random() < 0.8 ? "-" : "_") + region;
  }

  return code;
};

const randomSubset = (names: string[], random: () => number): string[] => {
  const picked = names.filter(() => random() < 0.5);
  return picked.length > 0
    ? picked
    : [names[Math.floor(random() * names.length)] ?? "general"];
};

test("property: accepted pagenos encode as plain digits; out-of-domain ones always throw", () => {
  const random = mulberry32(SEED);

  const pagenos: number[] = [
    0,
    1,
    2,
    255,
    2 ** 31,
    2 ** 53 - 1,
    2 ** 53,
    1e21,
    NaN,
    Infinity,
    -Infinity,
    0.5,
    -1,
    1.0000000001,
  ];

  for (let index = 0; index < CASES; index += 1) {
    pagenos.push(1 + Math.floor(random() * Number.MAX_SAFE_INTEGER));
  }

  const failures: string[] = [];

  for (const pageno of pagenos) {
    const isInDomain = Number.isSafeInteger(pageno) && pageno >= 1;
    const encoded = fromThrowable(() => encodePageno(pageno));

    if (Result.isSuccess(encoded)) {
      if (!isInDomain) {
        failures.push(`accepted out-of-domain pageno: ${pageno}`);
      } else if (
        !/^[1-9]\d*$/.test(encoded.success) ||
        Number(encoded.success) !== pageno
      ) {
        failures.push(`bad encoding of ${pageno}: ${encoded.success}`);
      }
    } else if (isInDomain) {
      failures.push(`rejected in-domain pageno: ${pageno}`);
    }
  }

  assertNoFailures(failures);
});

const REJECTED = "<rejected>";

const normalizeOrRejected = (value: string) => {
  const normalized = fromThrowable(() => normalizeLanguage(value));
  return Result.isSuccess(normalized) ? normalized.success : REJECTED;
};

test("property: language normalization is exactly the separator map; malformed codes are rejected", () => {
  const random = mulberry32(SEED + 1);
  const accepted = ["auto"];

  for (let index = 0; index < CASES; index += 1) {
    accepted.push(randomLocale(random));
  }

  const malformed = [
    "english",
    "zh-Hant",
    "EN",
    "en-",
    "en_US_XX",
    "pt_BR_",
    "1en",
    "en-1S",
    "e",
    "en--US",
    "AUTO",
  ];

  const failures: string[] = [];

  // The canonical form is a fixed point, so idempotence follows.
  for (const value of accepted) {
    const canonical = value.replaceAll("_", "-");
    const once = normalizeOrRejected(value);
    const twice = normalizeOrRejected(once);

    if (once !== canonical || twice !== canonical) {
      failures.push(`${value} -> ${once} -> ${twice}, expected ${canonical}`);
    }
  }

  for (const value of malformed) {
    if (normalizeOrRejected(value) !== REJECTED) {
      failures.push(`accepted malformed locale: ${value}`);
    }
  }

  assertNoFailures(failures);
});

// SearXNG's side of the wire (searx/webadapter.py): names split on commas,
// pageno and safesearch through isdigit() + int(), timeout_limit through
// float(), everything else verbatim.
const parseDigits = (raw: string) => (/^\d+$/.test(raw) ? Number(raw) : NaN);

const SEARX_PARSERS: Record<string, (raw: string) => unknown> = {
  categories: (raw) => raw.split(","),
  engines: (raw) => raw.split(","),
  pageno: parseDigits,
  safesearch: parseDigits,
  timeout_limit: Number,
};

// Every engine pages and filters by time, so the engine-drop guard never
// fires and the round trip below covers the encoding alone.
const capableListing: SearxngListing = {
  ...fixtureListing,
  engines: new Map(
    fixtureEngines.map((name) => [
      name,
      {
        categories: [],
        enabled: true,
        paging: true,
        shortcut: name,
        timeRange: true,
      },
    ]),
  ),
};

test("property: decoding the wire query through SearXNG's parsers recovers every argument", () => {
  const random = mulberry32(SEED + 2);
  const failures: string[] = [];

  for (let index = 0; index < CASES; index += 1) {
    const optional = {
      categories: randomSubset(fixtureCategories, random),
      engines: randomSubset(fixtureEngines, random),
      language: randomLocale(random),
      pageno: 1 + Math.floor(random() * Number.MAX_SAFE_INTEGER),
      time_range:
        TIME_RANGES[Math.floor(random() * TIME_RANGES.length)] ?? "day",
      timeout_limit: 0.1 + random() * 14.9,
    };

    // Each optional argument is present with probability 1/2.
    const arguments_: Record<string, unknown> = {
      ...Object.fromEntries(
        Object.entries(optional).filter(() => random() < 0.5),
      ),
      query: `round trip #${index} & symbols=✓ +%20`,
    };

    const { language, query, ...rest } = arguments_;

    const expected = {
      ...rest,
      format: "json",
      q: query,
      safesearch: 0,
      ...(typeof language === "string" && {
        language: language.replaceAll("_", "-"),
      }),
    };

    const encoded = fromThrowable(() =>
      encodeSearchQuery(arguments_, capableListing).toString(),
    );

    if (Result.isFailure(encoded)) {
      failures.push(
        `rejected ${JSON.stringify(arguments_)} (${String(encoded.failure)})`,
      );
      continue;
    }

    const pairs = [...new URLSearchParams(encoded.success)];

    const decoded = Object.fromEntries(
      pairs.map(([key, raw]) => [key, SEARX_PARSERS[key]?.(raw) ?? raw]),
    );

    if (
      pairs.length !== Object.keys(decoded).length ||
      !isDeepStrictEqual(decoded, expected)
    ) {
      failures.push(
        `${JSON.stringify(arguments_)} decoded as ${JSON.stringify(decoded)}`,
      );
    }
  }

  assertNoFailures(failures);
});

test("property: categories and engines are both present when supplied", () => {
  const random = mulberry32(SEED + 3);
  const failures: string[] = [];

  for (let index = 0; index < CASES; index += 1) {
    const categories = randomSubset(fixtureCategories, random);
    const engines = randomSubset(fixtureEngines, random);

    const parameters = encodeSearchQuery(
      { categories, engines, query: "q" },
      fixtureListing,
    );

    if (parameters.get("categories") !== categories.join(",")) {
      failures.push(`categories not encoded: ${categories.join(",")}`);
    }

    if (parameters.get("engines") !== engines.join(",")) {
      failures.push(`engines not encoded: ${engines.join(",")}`);
    }
  }

  assertNoFailures(failures);
});

test("property: out-of-domain values always throw, naming the parameter", () => {
  const random = mulberry32(SEED + 4);

  // "zz"+letter+digit never collides with the fixture names.
  const junkNames = (kind: "categories" | "engines"): [string, unknown][] => {
    const cases: [string, unknown][] = [];

    for (let index = 0; index < CASES; index += 1) {
      let name = "zz" + randomLetter(random) + Math.floor(random() * 10);
      if (kind === "engines") name += " news";
      cases.push([kind, [name]]);
    }

    return cases;
  };

  const cases: [string, unknown][] = [
    ...["", " ", "  ", "bogus", "general,", ",general"].map(
      (name) => ["categories", [name]] as [string, unknown],
    ),
    ["categories", "science"],
    ["engines", 5],
    ["engines", ["not-an-engine"]],
    ...junkNames("categories"),
    ...junkNames("engines"),
  ];

  for (const value of [0, -1, 2 ** 53, 1e21, NaN, Infinity, 1.5]) {
    cases.push(["pageno", value]);
  }

  for (const value of [0, -1, 15.5, 1e21, NaN, Infinity]) {
    cases.push(["timeout_limit", value]);
  }

  for (const value of ["decade", "", " week", "week "]) {
    cases.push(["time_range", value]);
  }

  for (const value of ["english", "zh-Hant", "en-", "AUTO"]) {
    cases.push(["language", value]);
  }

  const failures: string[] = [];

  for (const [parameter, value] of cases) {
    const encoded = fromThrowable(() =>
      encodeSearchQuery({ [parameter]: value, query: "q" }, fixtureListing),
    );

    if (Result.isSuccess(encoded)) {
      failures.push(
        `accepted out-of-domain ${parameter}: ${JSON.stringify(value)}`,
      );
    } else if (!String(encoded.failure).includes(parameter)) {
      failures.push(
        `rejected ${parameter} for another reason: ${String(encoded.failure)}`,
      );
    }
  }

  assertNoFailures(failures);
});

// --- seeded properties: the engine-drop guard -------------------------------

const GUARD_CATEGORIES = ["general", "it", "news"];

type BangKind =
  "category" | "engine" | "external" | "none" | "shortcut" | "unknown";

const SPECIFIC_BANGS = new Set<BangKind>(["category", "engine", "shortcut"]);

const BANG_CHOICES: BangKind[] = [
  "shortcut",
  "engine",
  "category",
  "unknown",
  "external",
];

interface GuardCase {
  bang: BangKind;
  categories: string[];
  engines: string[];
  listing: SearxngListing;
  pageno: number;
  timeRange: boolean;
}

const randomNames = (names: string[], random: () => number) =>
  random() < 0.4 ? [] : randomSubset(names, random);

const randomGuardCase = (random: () => number): GuardCase => {
  const names = Array.from(
    { length: 1 + Math.floor(random() * 5) },
    (_, index) => `e${index}`,
  );

  const engines = new Map(
    names.map((name, index): [string, EngineInfo] => [
      name,
      {
        categories: randomSubset(GUARD_CATEGORIES, random),
        enabled: random() < 0.55,
        paging: random() < 0.5,
        shortcut: `s${index}`,
        timeRange: random() < 0.5,
      },
    ]),
  );

  const bang: BangKind =
    random() < 0.55
      ? "none"
      : (BANG_CHOICES[Math.floor(random() * BANG_CHOICES.length)] ?? "none");

  return {
    bang,
    categories: randomNames(GUARD_CATEGORIES, random),
    engines: randomNames(names, random),
    listing: { categoryNames: new Set(GUARD_CATEGORIES), engines },
    pageno: 1 + Math.floor(random() * 3),
    timeRange: random() < 0.6,
  };
};

const BANG_QUERIES: Record<BangKind, string> = {
  category: "!it q",
  engine: "!e0 q",
  external: "!!s0 q",
  none: "q",
  shortcut: "!s0 q",
  unknown: "!notabang q",
};

const guardArguments = (guardCase: GuardCase) => ({
  categories: guardCase.categories,
  engines: guardCase.engines,
  pageno: guardCase.pageno,
  query: BANG_QUERIES[guardCase.bang],
  ...(guardCase.timeRange && { time_range: "week" }),
});

// In-domain arguments only, so the guard is the sole possible rejection:
// any other error escapes and fails the property (totality).
const isGuardRejecting = (guardCase: GuardCase): boolean => {
  const encoded = fromThrowable(() =>
    encodeSearchQuery(guardArguments(guardCase), guardCase.listing),
  );

  if (Result.isSuccess(encoded)) return false;

  if (
    encoded.failure instanceof Error &&
    GUARD_ERROR.test(encoded.failure.message)
  ) {
    return true;
  }

  throw encoded.failure;
};

// Reference model, from the specification rather than the implementation:
// reject iff no matching bang, a non-empty selection (enabled-first, falling
// back to disabled category members when categories were named), and every
// selected engine fails an active filter.
const isModelRejecting = (guardCase: GuardCase): boolean => {
  if (SPECIFIC_BANGS.has(guardCase.bang)) return false;
  const engines = [...guardCase.listing.engines];

  const enabledSelected = engines.filter(
    ([name, engine]) =>
      guardCase.engines.includes(name) ||
      (engine.enabled &&
        engine.categories.some((category) =>
          guardCase.categories.includes(category),
        )),
  );

  const selected =
    enabledSelected.length > 0 || guardCase.categories.length === 0
      ? enabledSelected
      : engines.filter(([, engine]) =>
          engine.categories.some((category) =>
            guardCase.categories.includes(category),
          ),
        );

  return (
    selected.length > 0 &&
    selected.every(
      ([, engine]) =>
        (guardCase.timeRange && !engine.timeRange) ||
        (guardCase.pageno > 1 && !engine.paging),
    )
  );
};

const capableEngine: EngineInfo = {
  categories: [],
  enabled: true,
  paging: true,
  shortcut: "capable",
  timeRange: true,
};

test("property: the guard agrees with the reference model and only ever throws its own error", () => {
  const random = mulberry32(SEED + 5);
  const failures: string[] = [];
  let rejections = 0;
  let disabledFallbackCases = 0;
  let specificBangCases = 0;
  let ignoredBangCases = 0;

  for (let index = 0; index < CASES; index += 1) {
    const guardCase = randomGuardCase(random);

    const label = JSON.stringify({
      ...guardCase,
      listing: [...guardCase.listing.engines],
    });

    if (SPECIFIC_BANGS.has(guardCase.bang)) specificBangCases += 1;
    else if (guardCase.bang !== "none") ignoredBangCases += 1;

    const hasEnabledMatch = [...guardCase.listing.engines].some(
      ([name, engine]) =>
        guardCase.engines.includes(name) ||
        (engine.enabled &&
          engine.categories.some((category) =>
            guardCase.categories.includes(category),
          )),
    );

    if (!hasEnabledMatch && guardCase.categories.length > 0) {
      disabledFallbackCases += 1;
    }

    const outcome = fromThrowable(() => isGuardRejecting(guardCase));

    if (Result.isFailure(outcome)) {
      failures.push(`unexpected ${String(outcome.failure)}: ${label}`);
      continue;
    }

    if (outcome.success) rejections += 1;

    if (outcome.success !== isModelRejecting(guardCase)) {
      failures.push(`guard ${String(outcome.success)} vs model: ${label}`);
    }
  }

  assertNoFailures(failures);
  // A generator that never reaches these branches would make the model check vacuous.
  assert.ok(rejections > CASES / 20, `only ${rejections} rejections`);
  assert.ok(disabledFallbackCases > 0, "no disabled-fallback cases");
  assert.ok(specificBangCases > 0, "no specific-bang cases");
  assert.ok(ignoredBangCases > 0, "no ignored-bang cases");
});

test("property: removing a filter never adds a rejection; a capable engine clears one", () => {
  const random = mulberry32(SEED + 6);
  const failures: string[] = [];

  for (let index = 0; index < CASES; index += 1) {
    const guardCase = randomGuardCase(random);
    const isRejected = isGuardRejecting(guardCase);
    const label = JSON.stringify(guardArguments(guardCase));

    if (!isRejected) {
      if (isGuardRejecting({ ...guardCase, timeRange: false })) {
        failures.push(`dropping time_range added a rejection: ${label}`);
      }

      if (isGuardRejecting({ ...guardCase, pageno: 1 })) {
        failures.push(`pageno 1 added a rejection: ${label}`);
      }

      continue;
    }

    if (isGuardRejecting({ ...guardCase, pageno: 1, timeRange: false })) {
      failures.push(`still rejected without filters: ${label}`);
    }

    const engines = new Map(guardCase.listing.engines).set(
      "capable",
      capableEngine,
    );

    if (
      isGuardRejecting({
        ...guardCase,
        engines: [...guardCase.engines, "capable"],
        listing: { ...guardCase.listing, engines },
      })
    ) {
      failures.push(`a capable explicit engine did not clear: ${label}`);
    }
  }

  assertNoFailures(failures);
});
