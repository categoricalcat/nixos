# Muse Glimmer 1.5 and Uncensored Model Refresh Plan

## Status: IMPLEMENTED LOCALLY — 2026-12-24 build/checks green; deployment is a user gate

## Objective

Add Meta Muse Glimmer 1.5 to `yitaishi`, bring every local model in `modules/services/ai/models.nix` to its latest available version and to an uncensored build, and upgrade `llama.cpp` to a build that supports 1.5 tool calling and the new models.

## Current state

- `yitaishi` (RX 7900 XTX 24 GiB, 32 GiB RAM) runs `cyrogen-vesper-31b-uncensored` and `qwen4-35b-a3b` through `llama-cpp.service`; `yifuwuqi` (680M APU, 19.3 GiB RAM) runs `qwen3.5-9b` and `starry-ocean-12b-uncensored`.
- `llama.cpp 1.1.1` is build 12977 (2026-12-04). Muse Glimmer 1.5 was released 2026-12-18; tool parsing requires upstream build b13580+ and the latest build is b13685.
- `qwen3.5-9b` is the official censored base and is the default for DSH/OpenCode on `yifuwuqi`; `trialAlts.mtp`, `trialAlts.gemma4-12b-qat` and `trialAlts.qwen38-27b` are also censored stock weights. `noobai` is uncensored but the default prompt asks for `safe`.
- `Qwen4-35B-A3B` base and uncensored builds are current at OS-Software Heretic v3; no v4 exists. `Starry Ocean` and `Cyrogen` have no newer base versions and are uncensored builds with residual refusals; no zero-refusal 31B RP replacement was found.

## Decisions

1. **llama.cpp source:** pin the latest upstream pre-release tag `b13685` (commit `5f85959`, 2026-12-24) in `nix/nvfetcher.toml` (source `llama-cpp`), plus the four Shaderc dependency commits from its `sources.json`, and override the nixpkgs `llama-cpp` package with reviewed-tag metadata binding, key-based `LLAMA_BUILD_NUMBER`/`LLAMA_BUILD_COMMIT` replacement, and a Vulkan-only `GGML_VULKAN_SHADERC_SOURCE_DIR` checkout whose four pinned revisions are verified against the unpacked `sources.json`. No stable tag supports Muse 1.5, so a nixpkgs bump alone is insufficient.
1. **Muse model:** add `muse-glimmer-1.5` on `yitaishi`, primary `synthetic0x/Muse-Glimmer-1.5-30B-Heretic-GGUF:Q4_K_M`; trial `IQ4_XS`; trial alternatives `AtomicChat/Muse-Glimmer-1.5-30B-Uncensored-GGUF:IQ4_XS` and `Xylolabs/Muse-Glimmer-1.5-30B-Uncensored-GGUF:Q4_K_M`. Context 65,536; text-only (no mmproj); reasoning default `high` with `low`/`medium`/`high`/`xhigh`; no DFlash-2 initially because Vulkan support has open correctness issues.
1. **qwen3.5-9b:** replace the censored base with `llmfan46/Qwen3.5-9B-Ultra-Uncensored-Heretic-GGUF:Q6_K`; trial quants `Q4_K_M` and `Q5_K_M`; trial alternatives `NullpoLab/Qwen3.5-9B-Heretic-ARA-v2` (via mradermacher Q6_K) and `OS-Software/gemma-4-12B-it-qat-q4_0-uncensored-heretic-v3-GGUF:Q4_0`; remove the censored MTP alt.
1. **Qwen3.8-27B alt:** replace censored `unsloth/Qwen3.8-27B-GGUF` with `0bserverx/Qwen3.8-27B-Heretic-Abliterated-Uncensored-GGUF:RVN-Q4_K_M-multilingual`, pin `hf-file = RVN-Q4_K_M-multilingual.gguf` so the `-mtp` sibling cannot be picked, and cap the alt at 65,536 context so Q8 KV fits 24 GiB.
1. **Uncensored image prompt:** remove `safe` from `noobai.promptPrefix`; the model and weights are already uncensored and the negative prompt has no safety tags.
1. **Keep current uncensored/current models:** `qwen4-35b-a3b` (OS-Software v3, latest of its line), `starry-ocean-12b-uncensored`, `cyrogen-vesper-31b-uncensored`, `artemis`, `dark-orthia`, `hauhau-qat`, and `noobai`. Residual refusal rates on the 31B/12B RP models are accepted because no zero-refusal replacement exists; `qwen4` keeps v3 because newer HauhauCS/AtomicChat derivatives have unverified fit and licensing.
1. **Eligibility:** all local registry models are uncensored builds. The explicit opt-in cloud DeepSeek routes (OpenCode/DSH) are outside the local registry and remain an exception; policy already requires per-task consent.

## Phases

### Phase 1 — llama.cpp b13685 package

- [x] Add `llama-cpp` and its Shaderc dependency pins to `nix/nvfetcher.toml`; regenerate `nix/sources/generated.{nix,json}` (nvfetcher picked b13685; generated files merged additively after the filtered run could not preserve untouched docker entries).
- [x] Add `packages/llama-cpp/default.nix` overriding the nixpkgs package to the nvfetcher `b13685` source and Shaderc checkout while preserving Vulkan/ROCm selection; skip the unused embedded UI/npm build.
- [x] Point `modules/services/ai/llama-cpp.nix` at the new package and verify the package builds (`llama-cpp-1.2.0-b13685`; `--version` reports `1.2.0 (build 13685, commit 5f85959)`; embedded UI/npm build skipped).

### Phase 2 — Model registry

- [x] Add `muse-glimmer-1.5` and its trials/alternatives to `modules/services/ai/models.nix`.
- [x] Replace `qwen3.5-9b` and its trials/alts; remove the censored MTP alt.
- [x] Replace `trialAlts.qwen38-27b` and cap its context.
- [x] Remove `safe` from the `noobai` prompt prefix.

### Phase 3 — Checks and documentation

- [x] Update `nix/checks/apps/default.nix` preset/DSH assertions; update SillyTavern/unit checks if needed.
- [x] Update `docs/src/services/ai-rocm.md`, `docs/src/hosts/yitaishi.md`, `docs/src/hosts/yifuwuqi.md`, and `docs/src/services/hosted-services.md`.
- [x] Run formatting and targeted checks: `llama-cpp-presets` (empty-cache preset rendering plus offline `hf-file` disambiguation), `dsh-patch-compose` (explicit `high` default + unified payload matrix), `sillytavern-settings-overlay` (exact preset pairs + Muse settings), `nix-unit-tests`, `contracts`, `docs`, `docs-registry-sync`, `ast-grep`, `nix fmt -- --fail-on-change` all pass. These checks verify static/offline configuration only, not live cache contents, weight downloads, GPU fit, speed or tool-call behavior.

### Phase 4 — User deployment gate

- [ ] Deploy `yitaishi` first, then `yifuwuqi`; check service health, `/models` (use `sudo llama-cache-prune [--delete]` on each host to prune stale replaced repos in `/var/cache/llama-cpp`), actual weight downloads/selection, tool-call round trips and peak VRAM.
- [ ] Optionally enable trial presets and measure Muse Glimmer 1.5 VRAM/tok/s and tool calls.

## Rollout order

1. Build and verify the `llama.cpp` package on the build mesh.
1. Evaluate both hosts and run the preset, DSH, SillyTavern, unit, docs and contracts checks.
1. User deploys `yitaishi` first (new Muse model and llama.cpp), verifies router health and downloads; then deploys `yifuwuqi` (new qwen3.5-9b, same llama.cpp).
1. Verify live `/models`, tool calls, context and VRAM before enabling trial presets or changing defaults further.

## Open questions

- Do residual refusals (Starry 13/100, Cyrogen/MeroMero 15/100, Artemis 12/100) satisfy "uncensored", or should those RP models be replaced once a zero-refusal successor exists?
- Should the explicit cloud DeepSeek routes be removed as well if "all" includes cloud models?
- Is 65,536 context sufficient for Muse, or should it later be raised toward 98,304 after a live VRAM measurement?
- Should DFlash-2 be enabled after the open Vulkan issues settle, and at which `spec-draft-n-max`?
