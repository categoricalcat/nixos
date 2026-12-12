// Unified one-command updater for all pinned hashes in this NixOS flake.

import fs from "node:fs";
import path from "node:path";
import { parseArgs } from "node:util";

import type { RunContext } from "./nix-fod.ts";
import type { Target } from "./targets.ts";

import { checkCoverage } from "./coverage.ts";
import { dispatchTarget } from "./handlers.ts";
import { createRunContext, findExecutable, runCommand } from "./nix-fod.ts";
import { TARGETS } from "./targets.ts";

const USAGE = `Usage: update-hashes [options] [targets...]

Update pinned upstream versions/revs and hashes across this NixOS flake.

Options:
  --flake            Run \`nix flake update\` first
  --rehash           Recompute hashes without bumping versions/revs
  --include-static   Also re-fetch vendor CDN and static dataset pins
  --dry-run          Discover updates without writing files
  --list             List all registered targets and exit
  --check-coverage   Verify every active hash in *.nix is registered
  --repo <path>      Path to flake root (default: auto-detect)
  -h, --help         Show this help text`;

export function findRepositoryRoot(explicit?: string): string {
  if (explicit) return path.resolve(explicit);
  let current = path.resolve(process.cwd());

  while (true) {
    if (fs.existsSync(path.join(current, "flake.nix"))) return current;
    const parent = path.dirname(current);
    if (parent === current) break;
    current = parent;
  }

  throw new Error(
    "Could not find flake.nix in current directory or any parent",
  );
}

export async function main(argv: readonly string[]): Promise<number> {
  const { positionals, values } = parseArgs({
    allowPositionals: true,
    args: [...argv],
    options: {
      "check-coverage": { default: false, type: "boolean" },
      "dry-run": { default: false, type: "boolean" },
      flake: { default: false, type: "boolean" },
      help: { default: false, short: "h", type: "boolean" },
      "include-static": { default: false, type: "boolean" },
      list: { default: false, type: "boolean" },
      rehash: { default: false, type: "boolean" },
      repo: { type: "string" },
    },
  });

  if (values.help) {
    console.log(USAGE);
    return 0;
  }

  if (values.list) {
    printTargetList();
    return 0;
  }

  const repositoryRoot = findRepositoryRoot(values.repo);
  if (values["check-coverage"]) return runCoverageCheck(repositoryRoot);

  const selected = selectTargets(positionals, {
    includeStatic: values["include-static"],
    rehash: values.rehash,
  });

  if (values.flake) {
    if (values["dry-run"]) {
      console.log(
        "[would-update] flake.lock           nix flake update (skipped under --dry-run)",
      );
    } else {
      console.log("Running nix flake update...");
      runCommand(findExecutable("nix"), ["flake", "update"], {
        cwd: repositoryRoot,
      });
    }
  }

  const context = createRunContext({
    dryRun: values["dry-run"],
    rehash: values.rehash,
    repoRoot: repositoryRoot,
  });
  const failures = await runTargets(selected, context);

  if (positionals.length === 0 && !values["include-static"] && !values.rehash) {
    const staticCount = TARGETS.filter(
      (target) => target.kind === "static_fetch",
    ).reduce((sum, target) => sum + target.hashCount, 0);
    console.log(
      `Skipped ${staticCount} static/TOFU hashes (pass --include-static to refresh).`,
    );
  }

  return failures > 0 ? 1 : 0;
}

export function selectTargets(
  names: readonly string[],
  options: { includeStatic: boolean; rehash: boolean },
): readonly Target[] {
  const byName = new Map(TARGETS.map((target) => [target.name, target]));

  if (names.length > 0) {
    const uniqueNames = [...new Set(names)];
    const unknown = uniqueNames.filter((name) => !byName.has(name));

    if (unknown.length > 0) {
      throw new Error(`Unknown target(s): ${unknown.join(", ")}`);
    }

    return uniqueNames
      .map((name) => byName.get(name))
      .filter((target): target is Target => target !== undefined);
  }

  return options.includeStatic || options.rehash
    ? TARGETS
    : TARGETS.filter((target) => target.kind !== "static_fetch");
}

function printTargetList(): void {
  for (const target of TARGETS) {
    const suffix = target.kind === "static_fetch" ? " [static]" : "";
    console.log(
      `${target.name.padEnd(20)} ${target.kind.padEnd(26)} (${target.hashCount}) ${target.path}${suffix}`,
    );
  }
}

function runCoverageCheck(repositoryRoot: string): number {
  const issues = checkCoverage(repositoryRoot);

  for (const issue of issues) console.error(`ERROR: ${issue}`);

  if (issues.length === 0) {
    const total = TARGETS.reduce((sum, target) => sum + target.hashCount, 0);
    const files = new Set(TARGETS.map((target) => target.path)).size;
    console.log(`OK: ${total} active hashes across ${files} files registered.`);
    return 0;
  }

  return 1;
}

async function runTargets(
  targets: readonly Target[],
  context: RunContext,
): Promise<number> {
  let failures = 0;

  for (const target of targets) {
    try {
      const outcome = await dispatchTarget(target, context);
      console.log(
        `[${outcome.status.padEnd(12)}] ${outcome.name.padEnd(20)} ${outcome.detail}`,
      );
      const warnings = outcome.warnings ?? [];

      for (const warning of warnings) {
        console.log(`  WARN: ${warning}`);
      }
    } catch (error) {
      failures += 1;
      const message = error instanceof Error ? error.message : String(error);
      console.error(`[error       ] ${target.name.padEnd(20)} ${message}`);
    }
  }

  return failures;
}

if (import.meta.main) {
  process.exitCode = await main(process.argv.slice(2));
}
