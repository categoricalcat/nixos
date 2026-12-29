import assert from "node:assert/strict";
import { Buffer } from "node:buffer";
import { globSync, readFileSync } from "node:fs";
import process from "node:process";
import { test } from "node:test";

import catalog from "./catalog.json" with { type: "json" };

const read = (file: string) => readFileSync(file, "utf8");
const root = "packages/ai-policies";

const rules = [
  "etiquette",
  ...Object.keys(catalog.mandatory).filter((name) => name !== "etiquette"),
];

const tasks = Object.keys(catalog.tasks);
const skills = [...rules, ...tasks];

const descriptions: Record<string, string> = {
  ...catalog.mandatory,
  ...catalog.tasks,
};

const skillNamePattern = /^[a-z0-9]+(-[a-z0-9]+)*$/;

const runnerNamePattern =
  /\b(?:opencode|dsh|deepseek-harness|claude code|codex|cursor|grok|antigravity|gemini cli|zed)\b/i;

const body = (name: string) => read(`${root}/${name}/body.md`);
const references = globSync("*/references/*", { cwd: root });
const manifest = process.env["profilesPath"];
if (!manifest) throw new Error("Expected a Home Manager policy manifest");

const profiles: Record<string, Record<string, string>> = JSON.parse(
  read(manifest),
);

function checkProfile(files: Map<string, string>, isOrchestrator: boolean) {
  const remaining = new Set(files.keys());

  const get = (path: string) => {
    const content = files.get(path);
    assert.ok(content && remaining.delete(path), `missing ${path}`);
    return content;
  };

  for (const name of rules) {
    const mdc = get(`.cursor/rules/${name}.mdc`);
    assert.equal(
      mdc,
      `---\nalwaysApply: true\n---\n\n${body(name)}`,
      `MDC: ${name}`,
    );
    const claude = get(`.claude/rules/${name}.md`);
    assert.ok(!claude.startsWith("---\n"), `scoped Claude rule: ${name}`);
    assert.equal(claude, body(name), `Claude rule: ${name}`);
  }

  const common = get(".config/zed/AGENTS.md");
  assert.ok(
    !common.startsWith("---\n"),
    "aggregate must not carry frontmatter",
  );
  checkRules(common);

  for (const task of tasks) {
    assert.ok(common.includes(`[${task}](~/.agents/skills/${task}/SKILL.md)`));
  }

  assert.equal(get(".codex/AGENTS.md"), common);
  assert.equal(get(".grok/AGENTS.md"), common);
  assert.equal(get(".gemini/GEMINI.md"), common);
  const copies = [".claude", ".cursor", ".gemini/config"];

  if (isOrchestrator) {
    for (const path of [".config/opencode/AGENTS.md", ".dsh/AGENTS.md"]) {
      assert.equal(get(path), common);
    }

    copies.push(".opencode");
  }

  for (const name of skills) {
    const text = get(`.agents/skills/${name}/SKILL.md`);
    checkSkill(name, text, files);

    for (const copy of copies) {
      assert.equal(get(`${copy}/skills/${name}/SKILL.md`), text);
    }
  }

  for (const reference of references) {
    const text = get(`.agents/skills/${reference}`);
    assert.equal(text, read(`${root}/${reference}`));

    for (const copy of copies) {
      assert.equal(get(`${copy}/skills/${reference}`), text);
    }
  }

  assert.deepEqual(
    [...remaining],
    [],
    `unexpected files: ${[...remaining].join(", ")}`,
  );
}

function checkRules(text: string) {
  for (const name of rules) {
    assert.equal(text.split(body(name)).length, 2, name);
  }

  for (const name of tasks) {
    assert.ok(!text.includes(body(name)), `task body leak: ${name}`);
  }
}

function checkSkill(name: string, text: string, files: Map<string, string>) {
  const { content, description } = parseSkill(name, text);
  const expectedBody = body(name);
  assert.ok(content.startsWith(expectedBody), `body mismatch in ${name}`);
  assert.ok(
    !runnerNamePattern.test(content),
    `runner-specific name in skill ${name}`,
  );
  assert.equal(description, descriptions[name], `description drift: ${name}`);

  for (const [, target] of content.matchAll(
    /\]\(\.\.\/([^/]+)\/SKILL\.md\)/g,
  )) {
    assert.ok(
      target && rules.includes(target) && target !== name,
      `invalid ruleRef ${target ?? ""} in ${name}`,
    );
    assert.ok(
      files.has(`.agents/skills/${target}/SKILL.md`),
      `missing ruleRef target ${target} in ${name}`,
    );
  }

  const linked = new Set<string>();

  for (const [, reference] of content.matchAll(/\]\((references\/[^)]+)\)/g)) {
    assert.ok(reference, `empty reference link in ${name}`);
    assert.ok(
      files.has(`.agents/skills/${name}/${reference}`),
      `dangling reference ${name}/${reference}`,
    );
    linked.add(`${name}/${reference}`);
  }

  const prefix = `.agents/skills/${name}/references/`;

  for (const file of files.keys()) {
    if (!file.startsWith(prefix)) continue;
    const relative = file.slice(".agents/skills/".length);
    assert.ok(linked.has(relative), `orphaned reference ${relative}`);
  }
}

function parseSkill(name: string, text: string) {
  const match = /^---\n([\s\S]*?)\n---\n\n([\s\S]*)$/.exec(text);
  assert.ok(match?.[1] && match[2], `invalid frontmatter in ${name}`);

  const fields = new Map(
    match[1].split("\n").map((line) => {
      const index = line.indexOf(":");
      assert.ok(index > 0, `malformed frontmatter line in ${name}`);
      return [line.slice(0, index).trim(), line.slice(index + 1).trim()];
    }),
  );

  const skillName = fields.get("name") ?? "";
  assert.equal(skillName, name, `skill name mismatch: ${skillName}`);
  assert.ok(
    skillName.length > 0 &&
      skillName.length <= 64 &&
      skillNamePattern.test(skillName),
    `invalid Agent Skills name: ${skillName}`,
  );
  const description: unknown = JSON.parse(fields.get("description") ?? '""');
  assert.ok(
    typeof description === "string" &&
      description.length > 0 &&
      description.length <= 1024,
    `invalid Agent Skills description in ${name}`,
  );
  assert.equal(fields.size, 2, `unexpected frontmatter keys in ${name}`);
  return { content: match[2], description };
}

function rendered(profile: string) {
  const paths = profiles[profile];
  assert.ok(paths, `missing profile ${profile}`);
  return new Map(Object.entries(paths).map(([key, path]) => [key, read(path)]));
}

test("the full managed gang, including standalone", () => {
  const hosts = ["yifuwuqi", "yitaishi", "yixiaoqing", "yichuang"];
  assert.deepEqual(
    new Set(Object.keys(profiles)),
    new Set([
      ...hosts.flatMap((host) => [`root@${host}`, `yi@${host}`]),
      ...hosts.slice(0, 3).map((host) => `workd@${host}`),
      "yijia",
    ]),
  );

  const bodies = globSync("*/body.md", { cwd: root }).map(
    (p) => p.split("/", 1)[0],
  );

  assert.deepEqual(new Set(bodies), new Set(skills));
});

for (const profile of Object.keys(profiles)) {
  test(`native rules, skill aliases and placement: ${profile}`, () => {
    if (profile.startsWith("root@")) {
      assert.deepEqual(
        profiles[profile],
        {},
        `${profile} is a reduced admin profile`,
      );
      return;
    }

    checkProfile(rendered(profile), profile.endsWith("@yifuwuqi"));
  });
}

function expectInvalid(
  mutate: (files: Map<string, string>) => void,
  expected: RegExp,
) {
  const files = rendered("yijia");
  mutate(files);
  assert.throws(() => checkProfile(files, false), expected);
}

test("negative fixtures: wrong triggers, broken links, orphans and leaks", () => {
  expectInvalid(
    (f) => f.delete(".cursor/rules/etiquette.mdc"),
    /missing .*etiquette\.mdc/,
  );
  expectInvalid(
    (f) =>
      f.set(
        ".cursor/rules/etiquette.mdc",
        (f.get(".cursor/rules/etiquette.mdc") ?? "").replace(
          "alwaysApply: true",
          "alwaysApply: false",
        ),
      ),
    /MDC: etiquette/,
  );
  expectInvalid(
    (f) =>
      f.set(
        ".claude/rules/etiquette.md",
        '---\npaths: "**"\n---\n\n' + body("etiquette"),
      ),
    /scoped Claude rule: etiquette/,
  );
  expectInvalid(
    (f) =>
      f.set(
        ".gemini/config/rules/etiquette.md",
        "---\nalwaysApply: true\n---\n\n" + body("etiquette"),
      ),
    /unexpected files: .*\.gemini\/config\/rules\/etiquette\.md/,
  );
  expectInvalid(
    (f) =>
      f.set(
        ".agents/skills/nixos/SKILL.md",
        (f.get(".agents/skills/nixos/SKILL.md") ?? "").replace(
          "name: nixos",
          "name: Nix--OS",
        ),
      ),
    /skill name mismatch/,
  );
  expectInvalid(
    (f) =>
      f.set(
        ".agents/skills/nixos/SKILL.md",
        (f.get(".agents/skills/nixos/SKILL.md") ?? "") +
          "\n[bad](references/missing.md)\n",
      ),
    /dangling reference nixos\/references\/missing\.md/,
  );
  expectInvalid(
    (f) => f.set(".agents/skills/nixos/references/orphan.md", "unused"),
    /orphaned reference nixos\/references\/orphan\.md/,
  );
  expectInvalid(
    (f) =>
      f.set(
        ".agents/skills/fp-check/SKILL.md",
        (f.get(".agents/skills/fp-check/SKILL.md") ?? "").replace(
          "../etiquette/SKILL.md",
          "../nixos/SKILL.md",
        ),
      ),
    /invalid ruleRef nixos in fp-check/,
  );
  expectInvalid(
    (f) =>
      f.set(
        ".config/zed/AGENTS.md",
        `${f.get(".config/zed/AGENTS.md") ?? ""}\n${body("orchestration")}`,
      ),
    /task body leak: orchestration/,
  );
  expectInvalid(
    (f) =>
      f.set(
        ".agents/skills/orchestration/SKILL.md",
        `${f.get(".agents/skills/orchestration/SKILL.md") ?? ""}\nUse OpenCode.\n`,
      ),
    /runner-specific name in skill orchestration/,
  );
});

test("the package previews the standalone user home", () => {
  const preview = process.env["preview"];
  assert.ok(preview);
  const files = rendered("yijia");

  for (const [target, content] of files) {
    assert.equal(read(`${preview}/${target}`), content);
  }

  assert.equal(references.length, 6);

  for (const reference of references) {
    const [name, ...target] = reference.split("/");
    assert.ok(name && body(name).includes(`](${target.join("/")})`));
    assert.ok(
      !runnerNamePattern.test(read(`${root}/${reference}`)),
      `runner-specific name in ${reference}`,
    );
  }
});

test("one mandatory copy per user-scope runner", (t) => {
  const files = rendered("yi@yifuwuqi");

  const sources = {
    claude: rules.map((name) => `.claude/rules/${name}.md`),
    codex: [".codex/AGENTS.md"],
    cursor: rules.map((name) => `.cursor/rules/${name}.mdc`),
    dsh: [".dsh/AGENTS.md"],
    google: [".gemini/GEMINI.md"],
    grok: [".grok/AGENTS.md"],
    opencode: [".config/opencode/AGENTS.md"],
    zed: [".config/zed/AGENTS.md"],
  };

  for (const [runner, paths] of Object.entries(sources)) {
    const home = paths.map((path) => files.get(path)).join("");
    checkRules(home);
    t.diagnostic(`${runner} home=${Buffer.byteLength(home)} bytes`);
  }

  assert.ok(Buffer.byteLength(files.get(".gemini/GEMINI.md") ?? "") <= 24_000);
});
