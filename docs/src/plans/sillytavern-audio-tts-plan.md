# SillyTavern Local Uncensored Audio & TTS Plan

## Status: PLANNED — engine decided 2026-11-29 (Orpheus-3B on `yitaishi`); no phase started

## Objective

Add local, uncensored, realistic Text-to-Speech (TTS) character voices to SillyTavern (`https://sillytavern.aset.love`) with declarative NixOS configuration, zero cloud telemetry or content filtering, and preservation of user-assigned character `voiceMap` mappings across restarts.

## Current state

- **LLM & image topology** (`modules/services/ai/models.nix`, `modules/services/ai/llama-cpp.nix`, `modules/services/ai/sd-cpp.nix`):
  - `yifuwuqi` (Radeon 680M APU) serves `deepseek-v4-pro-qwen3.5-9b-uncensored` and `mag-mell-12b-uncensored` via a `llama-server` router (`--models-max 1`).
  - `yitaishi` (Radeon RX 7900 XTX, 24 GiB VRAM) serves `qwen3.8-27b-uncensored` (`UD-Q4_K_XL`, 96k) and `cydonia-24b-uncensored` (`i1-Q4_K_M`, 64k) via a `llama-server` router (`--models-max 1`), plus `chroma1-hd` via `sd-server`.
  - `llama-cpp.nix` is single-instance: one router unit, one presets file. A second model added there would share `--models-max 1` and evict the chat model.
  - `sd-cpp.nix` is the precedent for a narrowed tailnet listener: `listenAddress` is the tailnet address, `IPAddressAllow` is `localhost` plus `allowedClients`, and weights are fetched by a separate `sd-cpp-fetch` unit so the serving unit can carry an address filter.
- **SillyTavern TTS extension** (`pkgs.sillytavern` `1.19.1`, `public/scripts/extensions/tts/`):
  - Upstream `defaultSettings` default `currentProvider` to `"ElevenLabs"` (cloud) with `ttsEnabled = false`.
  - **`OpenAI Compatible`** (`openai-compatible.js`) posts `{ model, input, voice, response_format: "mp3", speed }` through SillyTavern's backend route `/api/openai/custom/generate-voice`, so the browser never contacts the TTS host; the client is the SillyTavern process on `yifuwuqi`.
  - **Voice-map persistence hazard**: each provider stores `{ "<characterName>": "<voiceId>" }` in `extension_settings.tts.<Provider>.voiceMap` in `settings.json`. The overlay's recursive merge (`*`) must never carry a `voiceMap` key.
- **Packaging**:
  - Orpheus-3B ships as a GGUF fine-tune of Llama-3.2-3B, so `pkgs.llama-cpp` serves it unchanged.
  - Orpheus emits SNAC audio codes as tokens; turning them into PCM needs the SNAC decoder (`hubertsiuzdak/snac`, PyTorch). `snac` is **absent from nixpkgs** (`pkgs/by-name/sn/snac2` is an unrelated fediverse server) and must be packaged, along with the small HTTP shim that exposes `/v1/audio/speech`.

## Decisions

1. **Engine: Orpheus-3B on `yitaishi`.** Chosen for realism: natural prosody and inline emotion tags (`<laugh>`, `<sigh>`, `<gasp>`). Rejected: in-browser Kokoro (less natural) and Chatterbox (the SillyTavern provider fetches from the browser directly, so every client would need to reach `yitaishi`; PyTorch-on-ROCm packaging is heavier). Cost accepted: TTS works only while `yitaishi` is powered on.
1. **Own `llama-server` instance, not the router.** Orpheus runs in its own unit on its own port with a small context, so narrating a line never evicts the chat model. It lives in a new `modules/services/ai/orpheus-tts.nix` alongside the decoder unit rather than generalising `llama-cpp.nix` to multiple instances (one consumer does not justify the abstraction).
1. **SillyTavern reaches it through `OpenAI Compatible`.** The provider endpoint is the decoder's tailnet address; `yifuwuqi` is the only client, so the decoder's `IPAddressAllow` is `localhost` plus `yifuwuqi`'s tailnet address, mirroring `sd-cpp`'s `allowedClients`. No public vhost and no firewall rule (`tailscale0` is trusted on `yitaishi`; `listener-exposure` stays unchanged).
1. **Narrate quoted dialogue only, off by default.** `narrate_quoted_only = true`, `skip_codeblocks = true`, `skip_tags = true`, `pass_asterisks = false`, `enabled = false`. Off by default because the engine depends on `yitaishi` being up; the user toggles it per session.
1. **Preserve user `voiceMap` assignments.** Nix never emits `voiceMap`; `sillytavern-settings-overlay-test.sh` asserts that existing `extension_settings.tts.<Provider>.voiceMap` entries survive the overlay unchanged and that the overlay stays idempotent ($f(f(S)) = f(S)$).

## Phases

### Phase 1 — Declarative SillyTavern TTS overlay and `voiceMap` invariant

- Add `extension_settings.tts` defaults to `modules/services/ai/sillytavern.nix`: `currentProvider = "OpenAI Compatible"`, the Decision 4 filters, and the provider endpoint/model/default voice (endpoint from the registry entry added in Phase 2).
- Extend `modules/services/ai/sillytavern-settings-overlay-test.sh` with a fixture carrying a user `voiceMap`, asserting preservation and idempotence.

### Phase 2 — Orpheus TTS module on `yitaishi`

- Package `snac` (`buildPythonPackage` from PyPI) and the decoder shim (Orpheus-FastAPI or a minimal own server; see Open questions).
- `modules/services/ai/models.nix`: the Orpheus GGUF with a pinned SHA256.
- `modules/addresses/hosts.nix`: ports for the Orpheus `llama-server` (loopback) and the decoder (tailnet).
- `modules/services/ai/orpheus-tts.nix`: a weights-fetch unit with no address filter; the `llama-server` unit bound to loopback; the decoder unit bound to the tailnet address with `IPAddressAllow` = `localhost` + `allowedClients`; both spreading `systemdHardening` with recorded exceptions (DRM render node for the GPU unit), registered in the `modules/hardening.nix` inventory.

### Phase 3 — Verification, documentation, retirement

- `nix fmt -- --fail-on-change`, `nix flake check --no-build`, and build `.#checks.x86_64-linux.{sillytavern-settings-overlay,contracts,docs,docs-registry-sync}` plus the `yitaishi` units.
- Update `docs/src/services/ai-rocm.md`, `docs/src/services/hosted-services.md`, and `docs/src/hosts/yitaishi.md`.
- Delete this plan in the completing change set.

## Rollout order

- [x] **0.1** (User) Engine tier, narration scope and default toggle decided 2026-11-29 (Decisions 1 and 4).
- [ ] **0.2** (User) Answer the remaining open questions below.
- [ ] **1.1** (AI) Phase 1: `extension_settings.tts` defaults and the `voiceMap` assertions.
- [ ] **2.1** (AI) Phase 2: `snac` and decoder packages, `models.nix` entry, registry ports, `orpheus-tts.nix`, hardening inventory.
- [ ] **2.2** (AI) Run the Phase 3 checks and build the `yitaishi` and `yifuwuqi` toplevels.
- [ ] **3.1** (User) Switch `yitaishi`, then `yifuwuqi`; enable TTS in the UI, preview a voice, and narrate one message.
- [ ] **3.2** (AI) Verify `systemctl show -p IPAddressAllow` on the decoder over `ai-ssh`, update the docs, and retire this plan.

## Open questions

1. **Decoder implementation**: package Orpheus-FastAPI as-is, or write a minimal shim (request → `llama-server` completion → SNAC decode → MP3) that is easier to harden and audit?
1. **SNAC placement**: decode on CPU (simpler, no ROCm PyTorch) or on the GPU (lower latency)? The decoder is small; CPU is the default unless latency is unacceptable.
1. **Default voice**: which of Orpheus' built-in voices (`tara`, `leah`, `jess`, `leo`, `dan`, `mia`, `zac`, `zoe`) is the default?
1. **VRAM budget**: Orpheus at Q8 needs about 3–4 GiB next to `qwen3.8-27b-uncensored` at 96k context. Keep both resident and reduce the 27B context, or accept that the two cannot be loaded together?
