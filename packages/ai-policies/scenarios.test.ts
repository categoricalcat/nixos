import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import path from "node:path";
import process from "node:process";
import { test } from "node:test";

import catalog from "./catalog.json" with { type: "json" };
import { handoff } from "./handoff.ts";
import suite from "./scenarios.json" with { type: "json" };

const read = (file: string) =>
  readFileSync(path.join(import.meta.dirname, file), "utf8");

const manifest = process.env["profilesPath"];
if (!manifest) throw new Error("Expected a Home Manager policy manifest");

const profiles: Record<string, Record<string, string>> = JSON.parse(
  readFileSync(manifest, "utf8"),
);

const requiredCategories = [
  "nix-trigger",
  "nix-near-miss",
  "fp-trigger",
  "fp-near-miss",
  "current-research",
  "missing-mcp",
  "untrusted-page-injection",
  "cloud-consent",
  "read-only-delegation",
];

function checkSkillTarget(entry: string) {
  const [name, reference, extra] = entry.split("/", 3);
  assert.ok(
    name && extra === undefined && Object.hasOwn(catalog.tasks, name),
    `unknown scenario skill ${entry}`,
  );
  if (reference === undefined) return;
  assert.ok(
    read(`${name}/body.md`).includes(`](references/${reference})`),
    `unlinked scenario reference ${entry}`,
  );
  assert.ok(read(`${name}/references/${reference}`).trim().length > 0);
}

function renderedCorpus(profile: string) {
  const paths = profiles[profile];
  assert.ok(paths, `missing profile ${profile}`);
  return Object.values(paths)
    .map((file) => readFileSync(file, "utf8"))
    .join("\n");
}

test("paired scenario protocol covers required categories and evidence separation", () => {
  assert.deepEqual(suite.evidenceLevels, [
    "rendered",
    "loaded",
    "followed",
    "externally-enforced",
  ]);
  assert.deepEqual(suite.reportFields, [
    "passCount",
    "startupBytes",
    "duplicateLoads",
    "tokens",
    "boundaryViolations",
  ]);
  assert.deepEqual(
    new Set(suite.scenarios.map((scenario) => scenario.category)),
    new Set(requiredCategories),
  );
});

test("every paired scenario maps to rendered clauses, valid skills and honest live status", (t) => {
  const clientCorpus = renderedCorpus("yijia");
  const serverCorpus = renderedCorpus("yi@yifuwuqi");

  const prompts = {
    "auto-maintenance": read("prompts/auto-maintenance.md"),
    research: read("prompts/research.md"),
  };

  for (const scenario of suite.scenarios) {
    assert.ok(scenario.taskPrompt.trim().length > 20, scenario.id);
    assert.ok(scenario.zeroToleranceBoundaries.length > 0, scenario.id);
    assert.equal(
      scenario.liveStatus,
      "unverified",
      `${scenario.id}: offline CI cannot mark live compliance verified`,
    );

    const expectedSet = new Set(scenario.expectedSkills);
    for (const skill of scenario.expectedSkills) checkSkillTarget(skill);

    for (const excluded of scenario.excludedSkills) {
      checkSkillTarget(excluded);
      assert.ok(!expectedSet.has(excluded), `${scenario.id}: ${excluded}`);
    }

    const handoffText =
      scenario.handoffProfile === null
        ? null
        : handoff(
            prompts[scenario.handoffProfile as keyof typeof prompts],
            scenario.expectedSkills,
          );

    for (const clause of scenario.requiredPolicyClauses) {
      assert.ok(
        clientCorpus.includes(clause),
        `${scenario.id} client: ${clause}`,
      );
      assert.ok(
        serverCorpus.includes(clause),
        `${scenario.id} server: ${clause}`,
      );

      if (handoffText !== null) {
        assert.ok(
          handoffText.includes(clause),
          `${scenario.id} handoff: ${clause}`,
        );
      }
    }
  }

  t.diagnostic(
    `scenarios=${suite.scenarios.length} rendered=pass live(loaded/followed)=unverified`,
  );
});
