# Yifuwuqi-Only AI Orchestration & Cross-GPU Offload Plan

## Status: PLANNED — architecture decided 2026-12-09; no phase started

## Objective

Consolidate all AI agent orchestration (`opencode` and `dsh`) onto `yifuwuqi` alone so client hosts (`yitaishi`, `yixiaoqing`, `yichuang`) run zero local harnesses and access agents exclusively through `yifuwuqi`'s hosted services (`https://opencode.aset.love`, `https://dsh.aset.love`), while wiring bidirectional GPU inference offload inside `yifuwuqi`'s orchestrators so `smaug-27b-uncensored` (on `yitaishi`) offloads auxiliary, search, research, and parallel subagent work onto `yifuwuqi`'s local `ornith-1.5-9b-uncensored` (and vice versa).

## Current state

### Repository-verified

1. **Fleet-wide harness leakage** (`users/home/yijia.nix`, `users/programs/opencode.nix`, `modules/services/dsh/home.nix`, `modules/common.nix`, `modules/services/ai/opencode.nix`, `users/home/ai-policies.nix`):
   - `users/home/yijia.nix` imports `users/programs/opencode.nix` and `modules/services/dsh/home.nix` unconditionally across all Home Manager hosts (`yifuwuqi`, `yitaishi`, `yixiaoqing`, `yichuang`, and standalone `homeConfigurations.yijia`).
   - `modules/common.nix` imports `modules/services/ai/opencode.nix`, decrypting `sops.secrets."tokens/deepseek"` on every host where `programs.opencode.enable` is true (`yitaishi`, `yixiaoqing`, `yichuang`, `yifuwuqi`).
   - `users/home/ai-policies.nix` materializes `.opencode/skills`, `.config/opencode/AGENTS.md`, and `.dsh/AGENTS.md` on all hosts.
   - `users/programs/opencode.nix` and `modules/services/dsh/{home,patch}.nix` carry multi-host branches (`host != "yifuwuqi" || onYifuwuqi`, `if hostName == host`, and `yitaishi` default-model fallbacks) that have no consumer once orchestration is restricted to `yifuwuqi`.
   - Desktop clients (`yitaishi`, `yixiaoqing`) already generate Chrome web-app launchers for `https://opencode.aset.love/` and `https://dsh.aset.love/` from `allAddresses.hosts.yifuwuqi.services` via `modules/desktop/web-apps.nix`.
1. **Inference, tool, and build placement** ([AI & Local Inference](../services/ai-rocm.md), `modules/services/ai/{models,llama-cpp}.nix`, `users/home/mcp.nix`, `modules/distributed-builds.nix`):
   - `yifuwuqi` (24/7 server, Radeon 680M APU) runs `llama-cpp.service` on `127.0.0.1:11436` (`--models-max 1`, `--parallel 1`) serving `ornith-1.5-9b-uncensored` (`Q6_K`, 64k context, reasoning + tools), plus loopback SearXNG (`:24888`) and Firecrawl (`:24002`) bridged via `packages/firecrawl-mcp` (`users/home/mcp.nix`, already gated by `lib.mkIf onYifuwuqi`).
   - `yitaishi` (daytime workstation, RX 7900 XTX 24 GiB, off ~9–10h nightly) runs `llama-cpp.service` on `127.0.0.1,100.69.0.4:11436` (`--models-max 1`, `--parallel 1`) serving `smaug-27b-uncensored` (`Q4_K_M`, 96k context, `reasoningEffort = "xhigh"`, reasoning + tools), `sd-cpp.service` (`100.69.0.4:11437`), and `nix-builder` (`maxJobs = 16`, `speedFactor = 360`, `fallback = true` on `yifuwuqi` when offline).
1. **`opencode.service` PATH gap on `yifuwuqi`** (`modules/services/opencode.nix`, `users/users.nix`):
   - `systemd.services.opencode.path` includes only `[ fd ripgrep jq curl git rtk ]`, omitting `"/run/current-system/sw"` and `yi`'s Home Manager profile (both present on `dsh.service` in `modules/services/dsh/default.nix`). Sessions in `opencode.service` — including those driven by `yitaishi/smaug-27b-uncensored` — cannot invoke `ai-ssh` (`/run/current-system/sw/bin/ai-ssh`) or `nix` tools (`nix eval`, `nix fmt`, `nixos-rebuild build` offloading derivations back to `yitaishi`).
1. **Missing cross-GPU subagent & auxiliary offload on `yifuwuqi`** (verified against `opencode 2.4.4` `opencode debug agents` and `deepseek-harness 0.2.2-rc.3` `dsh --profile web --dump-config`):
   - **Single-slot contention (`--parallel 1`)**: Any auxiliary call or subagent dispatched to the active parent model queues serially behind or blocks that host's lone `llama-server` slot while the peer host's GPU sits idle.
   - **OpenCode (`users/programs/opencode.nix`)**: Built-in `title`, `summary`, and `explore` (`mode = "subagent"`) leave `model` unset, so a `yitaishi/smaug-27b-uncensored` session dispatches 5-word title requests, short PR summaries, and read-only `rg`/`fd` searches to `yitaishi`'s single 27B `xhigh` slot instead of `yifuwuqi`'s local `ornith-1.5-9b-uncensored`. Only `research` is pinned to `local/ornith-1.5-9b-uncensored#research`, and no named general subagents target `local/ornith` vs `yitaishi/smaug` explicitly.
   - **DeepSeek Harness (`modules/services/dsh/{home,patch}.nix`)**:
     - `session-title-llm` (`@deepseek-ai/dsh-session-title-first-prompt-llm`) omits `provider` and `model`, so `resolveRoute` sends a `4096`-token title call to the session's active model (`yitaishi/smaug-27b-uncensored` when Smaug is selected).
     - `subagent-model-selection-settings` (`@deepseek-ai/dsh-tool-subagent/model-selection-settings`) defaults to `enabled = false` and `allowedModels = []`. Without a recorded Session policy, `assertAllowedModelSelection` rejects cross-model `subagent` calls (`child LLM route "local/ornith-1.5-9b-uncensored" is not allowed for this Session`), blocking Smaug (`yitaishi`) from spawning Ornith (`yifuwuqi`) subagents and blocking Ornith from spawning Smaug subagents despite `preset-standard` already mounting `tool-subagent` with `modelSelection = true` and `modelDiscovery = true`.

## Decisions

1. **Single orchestrator on `yifuwuqi`; `yitaishi` is inference + build compute only.** `opencode` and `dsh` (services, CLI packages, Home Manager configs, `.opencode`/`.dsh` policy files, and `tokens/deepseek` + `passwords/opencode` secrets) exist only on `yifuwuqi`. Clients (`yitaishi`, `yixiaoqing`) use `https://opencode.aset.love` and `https://dsh.aset.love` behind Authelia (`modules/desktop/web-apps.nix`). Fold single-consumer `modules/services/ai/opencode.nix` into `modules/services/opencode.nix` and remove its `modules/common.nix` import.
1. **Smaug (`yitaishi`) executes its environment and auxiliary/parallel offload on `yifuwuqi`.** Even when `yitaishi/smaug-27b-uncensored` drives the primary turn, the session runs inside `yifuwuqi`'s harness:
   - Tools (`bash`, `fs`, `firecrawl-mcp` against loopback `:24002`/`:24888`, `ai-ssh`, and `nix` builds distributed back to `yitaishi` via `distributed-builds.nix`) execute on `yifuwuqi`. Align `opencode.service`'s `path` with `dsh.service` (`yi`'s profile + `"/run/current-system/sw"`).
   - Auxiliary LLM calls (`title`, `summary`, `explore`, `research` in OpenCode; `session-title-llm` in DSH) always run on `yifuwuqi`'s `local/ornith-1.5-9b-uncensored`, never occupying `yitaishi`'s `--parallel 1` slot and remaining 24/7 available when `yitaishi` is off.
   - **Compaction exception**: OpenCode's `compaction` agent and DSH's `compaction-basic` remain on the session's own model so a 96k `smaug-27b-uncensored` transcript (compacting at ~78.6k tokens) never overflows `ornith-1.5-9b-uncensored`'s 64k window.
1. **Explicit bidirectional GPU subagent offload across single-slot routers.**
   - **OpenCode**: Alongside `explore` and `research` on `local/ornith-1.5-9b-uncensored`, define two general-purpose (`mode = "subagent"`) cross-GPU workers inheriting `general`'s bounds (`question = deny`, `subagent = deny`, plus global `policies` invariant denies): `ornith` (`local/ornith-1.5-9b-uncensored` on `yifuwuqi` for parallel shell/test/triage offload when Smaug leads) and `smaug` (`yitaishi/smaug-27b-uncensored` on `yitaishi` for 96k-context reasoning/architecture/review offload when Ornith or DeepSeek leads).
   - **DSH**: Enable `subagent-model-selection-settings` in `modules/services/dsh/home.nix` with `allowedModels` derived from `models.nix` (`local/ornith-1.5-9b-uncensored` and `yitaishi/smaug-27b-uncensored`), unlocking `preset-standard`'s `subagent(provider, model, reasoning_effort, ...)` and `list_subagent_models` in both directions. Keep `auto-maintenance-dsh` isolated (`localOnly = true`, `session-title-llm` disabled).
   - **Shared routing prompt**: Author one concise `modules/services/ai/orchestration-prompt.md` appended to `yifuwuqi`'s `.config/opencode/AGENTS.md` and `.dsh/AGENTS.md` (`users/home/ai-policies.nix`) stating the `--parallel 1` cross-GPU fan-out rule (Smaug $\\to$ Ornith for parallel search/research/triage; Ornith $\\to$ Smaug for heavy 96k reasoning when `100.69.0.4:11436` is reachable, falling back to `local/ornith-1.5-9b-uncensored` when `yitaishi` is powered off).
1. **Zero new listeners or firewall rules.** Because only `yifuwuqi` orchestrates, `yifuwuqi`'s `llama-cpp` (`127.0.0.1:11436`), `searxng` (`:24888`), and `firecrawl` (`:24002`) remain strictly loopback-bound, and `yitaishi`'s firewall/listener contracts stay untouched.

## Acceptance criteria (spec-first)

| Criterion                                                                                                                                                                            | Affected hosts                                  | Check / gate                                                                                                                         |
| ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | ----------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------ |
| Non-orchestrator hosts carry no `opencode`/`dsh` services, packages, HM files, or `tokens/deepseek` / `passwords/opencode` secrets                                                   | `yitaishi`, `yixiaoqing`, `yirukou`, `yichuang` | New `ai-orchestrator-placement` contract in `nix/checks.nix` (verified by controlled regression probe before implementation cleanup) |
| `yifuwuqi` keeps `opencode.service`, `dsh.service`, both secrets, and exposes `ai-ssh` + `nix` on `opencode.service` `PATH`                                                          | `yifuwuqi`                                      | `ai-orchestrator-placement` + `hardening-baseline` contracts; rendered `opencode.service` unit inspection                            |
| Desktop clients retain `https://opencode.aset.love/` and `https://dsh.aset.love/` web-app launchers; standalone `homeConfigurations.yijia` still evaluates                           | `yitaishi`, `yixiaoqing`, `yijia`               | `nix build --no-link .#checks.x86_64-linux.yijia` + `nixosConfigurations.{yitaishi,yixiaoqing}` eval                                 |
| OpenCode v2 config validates against `pkgs.opencode.passthru.jsonschema.config` and wires `title`, `summary`, `explore`, `research`, `ornith`, and `smaug`                           | `yifuwuqi`                                      | `programs.opencode.validateFiles.config` during `nixosConfigurations.yifuwuqi` build + `nix-unit-tests`                              |
| DSH `cordis.patch.yml` composes `session-title-llm` (`local/ornith`) and `subagent-model-selection-settings` (both routes) cleanly without warnings in `--profile web --dump-config` | `yifuwuqi`                                      | Build-time check in `nix/checks.nix` running `dsh --profile web --patch <generated> --dump-config`                                   |
| Existing security, proxy, firewall, and documentation gates remain green                                                                                                             | Fleet                                           | `.#checks.x86_64-linux.{contracts,dsh-auto-continue,docs,docs-links,docs-registry-sync}` + `nix fmt -- --fail-on-change`             |

## Phases

### Phase 1 — `yifuwuqi`-only orchestrator boundary & contract gate

1. Add the `ai-orchestrator-placement` pure-eval contract in `nix/checks.nix` asserting that only `yifuwuqi` enables `services.{opencode,dsh}`, `home-manager.users.yi.programs.opencode`, `pkgs.deepseek-harness` in `yi`'s packages, `.dsh`/`.opencode` HM files, and `sops.secrets."tokens/deepseek"` / `"passwords/opencode"`. Confirm it fails against the current tree before editing modules, then passes after the edits below.
1. Gate `users/programs/opencode.nix` and `modules/services/dsh/home.nix` with `lib.mkIf onYifuwuqi` (matching `users/home/mcp.nix`), and strip dead non-`yifuwuqi` conditionals from `users/programs/opencode.nix` and `modules/services/dsh/{home,patch}.nix`.
1. Gate `.opencode/skills`, `.config/opencode/AGENTS.md`, and `.dsh/AGENTS.md` in `users/home/ai-policies.nix` to `onYifuwuqi`.
1. Move `sops.secrets."tokens/deepseek"` into `modules/services/opencode.nix` (owned `0400` by `yi:yi` under `config.services.opencode.enable`), delete `modules/services/ai/opencode.nix`, and remove its import from `modules/common.nix`.
1. Add `config.home-manager.users.yi.home.profileDirectory` and `"/run/current-system/sw"` to `systemd.services.opencode.path` in `modules/services/opencode.nix` so `opencode.service` reaches `ai-ssh` and `nix` identically to `dsh.service`.

### Phase 2 — Cross-GPU offload wiring (`smaug` $\\leftrightarrow$ `ornith`)

1. Create `modules/services/ai/orchestration-prompt.md` capturing the two-GPU single-slot (`--parallel 1`) offload rules and `yitaishi` offline fallback, and append it to `yifuwuqi`'s `.config/opencode/AGENTS.md` and `.dsh/AGENTS.md` in `users/home/ai-policies.nix`.
1. Extend `users/programs/opencode.nix` `settings.agents`:
   - Pin `title.model`, `summary.model`, and `explore.model` to `local/ornith-1.5-9b-uncensored` (leaving `compaction` unpinned).
   - Add `ornith` (`mode = "subagent"`, `model = "local/ornith-1.5-9b-uncensored"`) and `smaug` (`mode = "subagent"`, `model = "yitaishi/smaug-27b-uncensored"`) with `[ (deny "question" "*") (deny "subagent" "*") ]` permissions and explicit GPU-role descriptions.
1. Extend `modules/services/dsh/home.nix` `extraRows`:
   - Override `session-title-llm` with `provider = "local"` and `model = "ornith-1.5-9b-uncensored"` alongside upstream execution bounds (`targetWords = 5`, `targetCjkCharacters = 10`, `maxInputBytes = 4096`, `maxOutputTokens = 4096`, `timeoutMs = 60000`).
   - Override `subagent-model-selection-settings` with `enabled = true` and `allowedModels` derived from `models.nix` (`local/ornith-1.5-9b-uncensored` and `yitaishi/smaug-27b-uncensored`).
1. Add a `dsh-patch-compose` check in `nix/checks.nix` verifying `dsh --profile web --patch <home-patch> --dump-config` exits `0` with zero stderr `not found` warnings and emits both `session-title-llm` and `subagent-model-selection-settings`.

### Phase 3 — Verification, rollout, documentation, retirement

1. Run `nix fmt -- --fail-on-change`, evaluate all five `nixosConfigurations`, and build `.#checks.x86_64-linux.{contracts,yijia,dsh-auto-continue,dsh-patch-compose,docs,docs-links,docs-registry-sync}` plus the `yifuwuqi` and `yitaishi` system closures.
1. Deploy `yifuwuqi` and `yitaishi` (plus `yixiaoqing` when convenient), verify live behavior, update `docs/src/services/ai-rocm.md` and `docs/src/hosts/{yifuwuqi,yitaishi}.md`, and delete this plan in the completing change set.

## Rollout order

- [x] **0.1** (User) Single-orchestrator (`yifuwuqi`-only) and Smaug $\\to$ `yifuwuqi` offload architecture decided 2026-12-09.
- [ ] **0.2** (User) Confirm or adjust the two defaults in Open questions below.
- [ ] **1.1** (AI) Add `ai-orchestrator-placement` contract in `nix/checks.nix`, record expected failure on the unedited baseline, then implement Phase 1 (`yifuwuqi`-only scoping, `sops.secrets."tokens/deepseek"` consolidation, `opencode.service` `PATH`) and verify green contracts.
- [ ] **2.1** (AI) Implement Phase 2 (`orchestration-prompt.md`, OpenCode auxiliary + `ornith`/`smaug` subagents, DSH `session-title-llm` + `subagent-model-selection-settings`, `dsh-patch-compose` check) and run Phase 3 build/check gates.
- [ ] **3.1** (User) Switch `yifuwuqi` and `yitaishi` (e.g. `deploy .#yifuwuqi` and `deploy .#yitaishi`).
- [ ] **3.2** (AI) Verify live post-deploy state (`opencode.service` and `dsh.service` active on `yifuwuqi`; `ai-ssh yitaishi ls /etc/profiles/per-user/yi/bin` lists neither `opencode` nor `dsh`; session on `yitaishi/smaug-27b-uncensored` routes title + subagent offload to `yifuwuqi` `llama-cpp.service`), update docs, and retire this plan.

## Open questions

1. **OpenCode default primary model on `yifuwuqi`**: keep `deepseek/deepseek-flash` (`plan` on `deepseek/deepseek-flash#max`) as the initial session default with `local/ornith-1.5-9b-uncensored` and `yitaishi/smaug-27b-uncensored` selectable in the UI and subagents, or align OpenCode's default primary model with DSH (`local/ornith-1.5-9b-uncensored`)? (Plan assumes keeping `deepseek/deepseek-flash` unless changed.)
1. **Non-`opencode`/`dsh` editor policy files on client hosts**: keep portable IDE rule/skill copies (`~/.cursor`, `~/.claude`, `~/.gemini`, `~/.agents`, `~/.config/zed`) and `rtk` hooks on `yitaishi`/`yixiaoqing`, removing only `opencode` and `dsh`? (Plan assumes yes.)
