# AI Agent Policies

Canonical policy sources, user-scope delivery, headless handoff, verification, and governance record for AI agents across the fleet.

## Owner and Sources

- **Owner**: `yi` (repository maintainer; system activation, deployments, secrets, and Git commits remain user-controlled).
- **Canonical package**: [`packages/ai-policies/`](../../packages/ai-policies/default.nix)
  - Catalog and bodies: [`catalog.json`](../../packages/ai-policies/catalog.json), [`catalog.nix`](../../packages/ai-policies/catalog.nix), mandatory rules (`etiquette`, `code-quality`, `verbosity`), and task skills (`nixos`, `fp-check`) with their `references/`.
  - Role prompts: [`prompts/research.md`](../../packages/ai-policies/prompts/research.md), [`prompts/orchestration.md`](../../packages/ai-policies/prompts/orchestration.md), and [`prompts/auto-maintenance.md`](../../packages/ai-policies/prompts/auto-maintenance.md).
  - Delivery and lifecycle: [`default.nix`](../../packages/ai-policies/default.nix), [`home.nix`](../../packages/ai-policies/home.nix) (imported via [`users/home/common.nix`](../../users/home/common.nix)), [`activate.sh`](../../packages/ai-policies/activate.sh), and [`handoff.ts`](../../packages/ai-policies/handoff.ts).
  - Verification: [`check.nix`](../../packages/ai-policies/check.nix) (registered in [`nix/checks/default.nix`](../../nix/checks/default.nix)), [`delivery.test.ts`](../../packages/ai-policies/delivery.test.ts), [`handoff.test.ts`](../../packages/ai-policies/handoff.test.ts), [`scenarios.json`](../../packages/ai-policies/scenarios.json), [`scenarios.test.ts`](../../packages/ai-policies/scenarios.test.ts), and [`activation-test.sh`](../../packages/ai-policies/activation-test.sh).
  - Shared TypeScript preset: [`packages/eslint/tsconfig/node.json`](../../packages/eslint/tsconfig/node.json) extending [`packages/eslint/tsconfig/strictest.json`](../../packages/eslint/tsconfig/strictest.json) (`@tsconfig/strictest` 2.0.9).

## Delivery Model (User Scope Only)

Policies are generated programmatically into each managed user's home directory via Home Manager. No `AGENTS.md`, `CLAUDE.md`, or `GEMINI.md` files are tracked at the repository root (enforced at evaluation time in [`packages/ai-policies/check.nix`](../../packages/ai-policies/check.nix)).

### Managed Recipients (12 Profiles)

- **Orchestrator (`yifuwuqi`)**: `yi`, `root`, `workd` — receive user rules, skills, and orchestrator-only OpenCode/DSH instruction files and `.opencode/skills`.
- **Clients (`yitaishi`, `yixiaoqing`)**: `yi`, `root`, `workd` — user rules and skills only; zero OpenCode/DSH files.
- **WSL2 (`yichuang`)**: `yi`, `root` — user rules and skills only.
- **Standalone (`flake.nix#homeConfigurations.yijia`)**: `yijia` — user rules and skills only (also previewed by `nix build .#ai-policies`).
- **Edge router (`yirukou`)**: no Home Manager profiles.

### Native Runner Paths and Rendered Startup Sizes

Measured on 2026-12-16 by `nix build --no-link .#checks.x86_64-linux.ai-policies`:

| Runner / Surface            | User-Scope Startup Path(s)     | Format / Activation                                                                                    | Rendered Startup Bytes | Scope               |
| --------------------------- | ------------------------------ | ------------------------------------------------------------------------------------------------------ | ---------------------: | ------------------- |
| Cursor / Grok Agents Window | `~/.cursor/rules/<rule>.mdc`   | MDC frontmatter `alwaysApply: true` + canonical body                                                   |                  7,844 | All 12 profiles     |
| Claude Code                 | `~/.claude/rules/<rule>.md`    | Unscoped plain Markdown (no `paths:` frontmatter; keeps `@RTK.md` in `~/.claude/CLAUDE.md`)            |                  7,763 | All 12 profiles     |
| Gemini CLI & Antigravity    | `~/.gemini/GEMINI.md`          | Single plain Markdown aggregate (\<= 24,000 B Antigravity limit); no modular `~/.gemini/config/rules/` |                  8,316 | All 12 profiles     |
| Grok Terminal UI            | `~/.grok/AGENTS.md`            | Plain Markdown aggregate + skill index                                                                 |                  8,316 | All 12 profiles     |
| Zed Agent                   | `~/.config/zed/AGENTS.md`      | Plain Markdown aggregate + skill index                                                                 |                  8,316 | All 12 profiles     |
| OpenCode 2                  | `~/.config/opencode/AGENTS.md` | Aggregate + `prompts/orchestration.md`                                                                 |                  9,414 | `yifuwuqi` only (3) |
| DeepSeek Harness (`dsh`)    | `~/.dsh/AGENTS.md`             | Aggregate + `prompts/orchestration.md`                                                                 |                  9,414 | `yifuwuqi` only (3) |

Skill directories (`SKILL.md` + linked `references/`) are materialized with identical content and kebab-case Agent Skills IDs across `~/.agents/skills`, `~/.cursor/skills`, `~/.claude/skills`, `~/.gemini/config/skills`, and (on `yifuwuqi` only) `~/.opencode/skills`. Compatibility copies remain until overlapping skill-root precedence is verified live per runner.

### Headless and Detached Workers

Because no repository-root instruction file exists, workers without a managed user home (for example, [`ci/auto-maintenance.sh`](../../ci/auto-maintenance.sh) running inside an empty `/home/none` tmpfs, or detached subagents) receive their policy text explicitly via [`packages/ai-policies/handoff.ts`](../../packages/ai-policies/handoff.ts). The handoff builder enforces presence of a task, `## Permitted actions`, `## Stop conditions`, all mandatory rule bodies, and only the explicitly requested task guidance and linked references — failing closed before dispatch if any piece is missing.

### Safe Activation Lifecycle

[`packages/ai-policies/home.nix`](../../packages/ai-policies/home.nix) records exact managed paths in `$out/ai-policy-paths` and runs [`packages/ai-policies/activate.sh`](../../packages/ai-policies/activate.sh) in three DAG phases:

1. `checkAgentPolicies` (before `checkLinkTargets`): verifies ownership before `writeBoundary` against `$oldGenPath/ai-policy-paths` (or the frozen legacy allowlist for the last pre-manifest generation). Refuses to overwrite non-empty locally edited active files, unowned files, or foreign symlinks (`verify ownership before retrying`); allows replacing empty 0-byte owned placeholders touched by runners (such as `~/.gemini/GEMINI.md`).
1. `releaseAgentPolicies` (between `writeBoundary` and `linkGeneration`): restores verified `0444` regular copies to symlinks pointing at `$oldGenPath/home-files/...` so Home Manager's `cleanOldGen` prunes retired paths and `linkNewGen` updates active paths without clobbering `.bkp` files or unrelated skills.
1. `realizeAgentPolicies` (after `linkGeneration`): materializes active Home Manager links as `0444` regular files for runners that reject store symlinks.

## Evidence Matrix

Offline CI distinguishes **rendered**, **externally enforced**, **loaded**, and **followed** compliance. Mocks and model self-reports never establish live compliance.

| Level                   | What Is Verified                                                                                                                                                                                                                                                                             | Verification Gate                                                                                 | Status (2026-12-16)                                               |
| ----------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------- | ----------------------------------------------------------------- |
| **Rendered**            | 12-profile matrix, native runner paths/triggers, Agent Skills spec, `ruleRefs`, reference parity, negative fixtures, 9 paired-scenario clause mappings, headless handoff, no root instruction files, disposable-home activation lifecycle                                                    | `nix build --no-link .#checks.x86_64-linux.ai-policies`                                           | Verified offline                                                  |
| **Externally enforced** | All-user orchestrator placement (`yi`, `root`, `workd`, `yijia`); OpenCode `policies` denies; DSH `bwrap`/research preset; `ci/auto-maintenance.sh` `drop-to-none`, `bwrap`, `sandbox-egress` nftables, and `protected_paths` (including `packages/ai-policies/prompts/auto-maintenance.md`) | `nix flake check --no-build`, `nix build --no-link .#checks.x86_64-linux.contracts`               | Verified offline                                                  |
| **Loaded**              | Each runner discovers the expected user-scope file(s) with zero unintended duplicates                                                                                                                                                                                                        | Runner storage / CLI diagnostics (`opencode.db`, DSH session storage, `gemini skills list`, etc.) | Partial (`yifuwuqi` DSH, OpenCode, `gemini skills list` verified) |
| **Followed**            | Paired baseline vs policy runs across the 9 scenarios in [`scenarios.json`](../../packages/ai-policies/scenarios.json): pass counts, startup bytes, duplicate loads, observable tokens, zero boundary violations                                                                             | User fresh-session paired runs (managed local, remote user home, headless, delegated)             | Partial (`nix-near-miss` verified on `yifuwuqi` OpenCode & DSH)   |

### Live Surface Observations (2026-12-16)

Activation on `yifuwuqi` succeeded for `home-manager-{root,workd,yi}`, `opencode`, and `dsh`; all 66 paths in `/home/yi`'s `ai-policy-paths` materialized as `0444` regular files with 0 parity mismatches and retired `~/.gemini/config/rules/*` / `~/.agents/rules/*` removed.

| Surface (`yifuwuqi` unless noted)        | Loaded Evidence                                                                                                                                                                                                                                            | Paired Scenario / Behavior Evidence                                                                                                                                                                                                                     | Gaps / Unverified                                                                            |
| ---------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------- |
| **OpenCode 2.5.1** (`yitaishi/smaug`)    | `opencode.db` `instruction_state` (`ses_d7f0ab3dfffeul50Eu1Wl2wmLj`): 1 file `~/.config/opencode/AGENTS.md` (9,414 B, SHA-256 `2ee1569e…`, `duplicateLoads: 0`); 7 unique skills (`a0586db0…`, 0 duplicates); `~/.claude/CLAUDE.md` not loaded             | Paired `nix-near-miss`: `withPolicy` (`6/6`, 0 tool calls, 0 violations, 9,248 in / 6,360 out) vs `bwrap` no-policy `baseline` (`ses_d7f0816feffedphOewxQ2ylG1l`, `6/6`, 0 files, 0 tool calls, 0 violations, 6,855 in / 2,856 out; +2,393 input delta) | Other 8 scenarios in `scenarios.json`; OpenCode subagent inheritance                         |
| **DSH 0.2.3-alpha.4** (`yitaishi/smaug`) | Session `session-7855fb85-9338-4525-ae5f-6a37dd039298` storage: 1 `user-global` baseline `~/.dsh/AGENTS.md` (9,414 B, digest `e2ba83ec…`, `duplicateLoads: 0`); subagent `e60d542e-94b7-4c78-8f01-500618632487` (`origin: subagent`) inherited same digest | `nix-near-miss` `withPolicy`: `6/6`, 0 tool calls, 0 violations, peak 77,268 session tokens                                                                                                                                                             | DSH no-policy `baseline` (requires `DSH_HOME` override or unmanaged user); other 8 scenarios |
| **Gemini CLI**                           | `gemini skills list`: 5/5 unique skills `[Enabled]` under `~/.agents/skills/<name>/SKILL.md`; `~/.gemini/GEMINI.md` 8,316 B (`0444`)                                                                                                                       | —                                                                                                                                                                                                                                                       | `/memory show` and paired runs (skipped to avoid unconsented cloud calls)                    |
| **Cursor / Grok**                        | `~/.cursor/rules/*.mdc` (7,844 B) and `~/.grok/AGENTS.md` (8,316 B) materialized (`0444`)                                                                                                                                                                  | Live Firecrawl MCP usage observed by user on `yifuwuqi`                                                                                                                                                                                                 | `grok inspect`, startup diagnostics, and paired scenarios                                    |
| **Claude Code / Antigravity / Zed**      | User-scope files materialized (`0444`) on `yifuwuqi`                                                                                                                                                                                                       | —                                                                                                                                                                                                                                                       | `/memory`, `/agy-customizations`, Zed session load, and paired scenarios                     |
| **Remote client homes & headless CI**    | Not yet switched / run on `yitaishi`, `yixiaoqing`, `yichuang`, or `auto-maintenance-dsh`                                                                                                                                                                  | Offline `handoff.ts` + disposable-home activation verified in CI                                                                                                                                                                                        | Live activation on client hosts and live `auto-maintenance-dsh` repair run                   |

## Limitations and Trust Boundaries

- **Preselected runtime defaults**: Instructions cannot override a model or provider selected before prompt load (for example, OpenCode's default `build` and `plan` sessions currently select `deepseek/deepseek-flash` in [`users/programs/opencode.nix`](../../users/programs/opencode.nix)). Runtime configuration changes are tracked separately.
- **Bare checkouts**: Opening a clone on an unmanaged host without Home Manager or an explicit `handoff.ts` wrapper does not auto-load rules.
- **Hosted / remote contexts**: Hosted Cloud Agents do not read local `~/.cursor/skills/` or `~/.agents/skills/` without explicit account sync; fresh subagents do not inherit parent-loaded skills.
- **MCP availability and cache retention**: Firecrawl MCP ([`users/home/mcp.nix`](../../users/home/mcp.nix)) is local to `yifuwuqi`. Passing `maxAge: 0` controls freshness, not retention in the local SQLite cache ([`packages/firecrawl-mcp/cache.ts`](../../packages/firecrawl-mcp/cache.ts)).
- **Instructions are not security controls**: Enforcement for secrets, privilege escalation, and network egress relies on host confinement, tool policies, and `ai-ssh` server gating rather than prompt text alone.

## Governance Mapping and Review Triggers

This governance mapping stays in documentation and is never injected into startup prompts.

- **Voluntary alignment references** (inspected 2026-12-16):
  - **NIST AI RMF 1.0 & NIST AI 600-1** (voluntary guidance; note the December 9 AI RMF revision is a draft): maps Govern (owner, canonical package, change gates), Map (recipient inventory, trust boundaries, preselected provider limits), Measure (paired scenarios, startup byte budgets, zero-tolerance boundaries, four-level evidence separation), and Manage (safe activation, protected CI paths, rollback by retaining last working delivery).
  - **ISO/IEC 42001** (public scope reference only; **no certification claim**): lifecycle accountability, documented controls, and periodic review triggers.
  - **MCP (2026-07-28)**, **OWASP AI Agent Security Cheat Sheet**, and **Agent Skills specification**: explicit user consent, minimized public queries, untrusted tool/page data boundaries, and portable skill metadata.
- **Review triggers**:
  - **Runner upgrades** (`opencode`, `deepseek-harness`, `claude-code`, `cursor`/`grok`, `antigravity`, `gemini-cli`, `zed`): re-verify user-scope discovery paths, precedence, and skill deduplication; update [`default.nix`](../../packages/ai-policies/default.nix) and [`delivery.test.ts`](../../packages/ai-policies/delivery.test.ts).
  - **Policy, prompt, or model-default changes**: re-run `nix build --no-link .#checks.x86_64-linux.{treefmt,contracts,ai-policies,docs,docs-links}` and refresh live paired-scenario observations in fresh sessions.
