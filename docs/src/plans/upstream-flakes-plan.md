# First-party flake inputs for remaining sources

Status: Deferred pending compatible upstream outputs. Inventory checked 2026-12-24.

## Objective

Move an updater target to `flake.lock` when its own repository ships a flake that provides the artifact we use. Track the upstream default branch and let CI check each locked revision.

## Current state

The [llama.cpp flake](https://raw.githubusercontent.com/ggml-org/llama.cpp/master/flake.nix) and [SeeNix flake](https://raw.githubusercontent.com/fzakaria/seenix/main/flake.nix) cover six former nvfetcher entries. [Upstream llama.cpp packaging](https://raw.githubusercontent.com/ggml-org/llama.cpp/master/.devops/nix/package.nix) owns Shaderc, glslang, SPIRV-Tools and SPIRV-Headers. Do not track those dependencies independently.

The remaining inventory is 36 entries in `nix/nvfetcher.toml`, six packages in `nix/update-pkgs.nix` and two files in `nix/hf-lfs.json`. No matching first-party package output was found. Checks covered root `flake.nix` on the identified default branches, not every subdirectory or historical tag.

## Decisions

- Require an upstream package or asset output for `x86_64-linux`. A dev shell, third-party flake, source-only input or unrelated package is not equivalent.
- Recheck the default branch before each migration. Follow shared inputs where compatible. Resolve the branch tip at lock time, never during evaluation or service startup.
- Preserve the current artifact until the replacement passes its consumer checks. Do not treat a branch commit as a release asset, an OCI digest or a model checksum.

## Phases

### 1. Application and audio repositories

- [ ] (AI) Recheck `soularr` and `sillytavern-settings` on `main`. Verify Soularr's launch path and Python imports, and the preset and bias file paths in `hosts/yifuwuqi/services.nix`.
- [ ] (AI) Recheck `yabridge` on `master`. Preserve Wine staging, the two local patches and `yabridgectl` compatibility in `modules/audio/wine-launcher.nix`.
- [ ] (AI) Recheck `rustortion-standalone` and `rustortion-plugin` together on `OpenSauce/rustortion` (`main`). Require both outputs at the same revision. For `faudio` check `Kron4ek/FAudio-Builds` (`master`) for the Windows DLLs used by Toontrack.
- [ ] (AI) Recheck `virtuosity-drums` (`master`) and `free-midi-chords` (`main`) for the SFZ and extracted MIDI layouts in `modules/audio/home.nix`.
- [ ] (AI) Recheck `fluxer` on `fluxerapp/fluxer` (`main`) for the Linux desktop app. Verify URL handling, desktop actions and launcher flags.

### 2. Language packages and locally built tools

- [ ] (AI) Recheck `slskd-api` (`bigoulours/slskd-python-api`), `fsb5` (`HearthSim/python-fsb5`), `tpk_ar` and `unitypy` (`K0lb3`). Require importable packages for the pinned Python ABI and test the native library paths used by `packages/zero-parades`.
- [ ] (AI) Recheck `node-types` (DefinitelyTyped) and `undici-types` (Undici) together. Preserve the dependency range and type-check consumers of `nix/node-types.nix`.
- [ ] (AI) Recheck `torrent-indexer`, `tpm-fido2` and `adguard-exporter` on their default branches. Require buildable Go dependencies, matching executable names and the fingerprint integration where applicable. Recheck `sdcpp-webui` only for an output that matches the server's frontend revision.
- [ ] (AI) Keep `eslint-env` local: it describes this repo's npm lockfile and rules, not an upstream ESLint binary. Revisit only if the local build contract changes.

### 3. Archives, models and containers

- [ ] (AI) Recheck `drums-groove`, `piano-maestro` and `songs-lakh-clean` for official dataset outputs, not training code. Keep `amp-locker`, `drum-locker`, `mt-power-drum-kit` and `amplitube` on vendor downloads until a publisher provides an equivalent flake. `amplitube` currently fetches the IK Product Manager installer.
- [ ] (AI) Recheck `noobai-models`: `Laxhar/noobai-XL-Vpred-1.0` and `madebyollin/sdxl-vae-fp16-fix` have no root flake on `main`. Preserve file-specific LFS verification and avoid fetching weights during evaluation.
- [ ] (AI) Check for publisher-provided image outputs for `cloudflared`, `firecrawl`, `firecrawl-nuq-postgres`, `firecrawl-playwright`, `firecrawl-rabbitmq`, `firecrawl-redis`, `gluetun`, `localtonet`, `omada-controller`, `pinepods`, `pinepods-postgres`, `pinepods-valkey`, `playit-agent`, `qbittorrent` and `slskd`. Verify registry, architecture, digest and container behavior. A native service conversion requires separate approval.

## Rollout order

1. For each eligible candidate, verify the upstream output and build it in isolation. Compare it with the existing consumer contract.
1. Wire the input and migrate consumers together. Remove only the corresponding updater entries and generated records. For `nix-update`, also align `nix/update-pkgs.nix`, `nix/ast-grep/rules/no-unmanaged-hashes.yml` and `packages/update-hashes/update-hashes.sh`.
1. Run `nix build --no-link .#update-hashes .#checks.x86_64-linux.nix-unit-tests`, affected consumer checks and host evaluations. Confirm unrelated lock nodes and hashes did not change. Roll back the input and consumer together on failure.
1. (User) Review the resulting diff and CI before deployment.

## Open questions

- No authoritative public source repository was verified for `localtonet` or the proprietary installers. Recheck publisher links before claiming any of them supports flakes.
- If preserving the exact release channel conflicts with following the default branch, keep the existing updater until that consumer's compatibility requirements are settled.
