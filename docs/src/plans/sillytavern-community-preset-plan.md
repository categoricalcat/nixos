# SillyTavern Community Preset Rollout

Status: active on `yifuwuqi` since 2026-12-07 11:31 (service clean, `NRestarts=0`, plugin loaded, all four merged presets installed, per-model `/tokenize` IDs captured: `Sorry` → 37001 on Starry Ocean vs 18572 on Ornith). Remaining: browser-side check that each `generate` request's `logit_bias` matches the active model's IDs.

## Objective

Apply the pinned Marinara prompts and editable bias to Nix chat profiles on `yifuwuqi`. Keep Nix model tuning authoritative and leave manual personas and non-Nix startup settings alone.

## Current state

- The host pins both assets by immutable Git revision and SRI. The module uses one validated community projection for startup and for the four model presets plus the legacy PaintedFantasy alias.
- SillyTavern 1.19.1 maps these CUSTOM aliases to the GPT-3.5 tokenizer. The packaged extension replaces those IDs before normal chat generation using a server plugin behind SillyTavern's normal request checks. The plugin queries the selected llama.cpp model's `/tokenize` endpoint. No upstream source is patched.

## Decisions

- Preserve the stock bias dropdown and edits. Token IDs are resolved in UI order, with the last entry winning on overlaps. An unavailable tokenizer leaves that chat request unbiased and is retried on the next request.
- Only registered CUSTOM endpoint/model pairs are changed. Separate third-party calls that bypass SillyTavern's normal chat-generation event keep stock behavior.
- Nix-profile startup reapplies the managed prompts and bias. Rollback reverts the code but does not restore mutable `settings.json`; keep a pre-activation backup if those previous values are needed.

## Phases

1. Validate the installed and startup artifacts against the two upstream pins and the no-base Nix configuration.
1. Check the packaged extension and plugin against distinct stub vocabularies, including UI edits, selection, routing, failure, and retry.
1. Activate and check real model token IDs through the browser chat path.

## Rollout order

- [x] (AI) Passed targeted formatting/lint, `nix eval .#nixosConfigurations.yifuwuqi.config.system.build.toplevel.drvPath`, and `nix build --no-link .#checks.x86_64-linux.sillytavern-settings-overlay`.
- [ ] (User) On `yifuwuqi`, run `nixos-rebuild switch --flake .#yifuwuqi`. Reload a browser tab with a Nix profile active, confirm the Marinara prompts and editable bias are selected, and send a test message. Switch between Starry Ocean and Ornith and repeat. In DevTools Network, compare each chat `generate` request's `logit_bias` to the corresponding plugin `bias` response and the model's `/tokenize` IDs for a known entry. A successful response alone is not evidence that the IDs are correct.
- [ ] (AI) Record confirmed runtime evidence and retire this plan.

## Open questions

None.
