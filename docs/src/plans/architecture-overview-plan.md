# Architecture and foundation overview

Status: Implementation in progress 2026-12-21. Phases 0–7 are in `a1752bd`. Phase 8 enable flags are in the worktree, not deployed. Touched Nix parses, and `nixfmt` 1.5.0 formatted it. Toplevel drvPaths evaluated before that format: `yichuang`, `yixiaoqing`, `yitaishi`, `yirukou`, `yifuwuqi`. LUKS window still open.

## Objective

Give the gang flake one readable architecture: declared host roles, one registry, one enablement contract, and directories that match ownership. Close **code-breakage** gaps first, then **security** gaps. Clean stale imports and comments without deleting Nix files unless a file is truly unreferenced.

## Current state

Read-only audit of the tree on `yifuwuqi`, then a second source-inspection QA. Secret payloads were not opened. No `nix flake check`, no `nix eval` of `yichuang`, no live host inspection. Evidence level: source inspection only.

The live design already has strong spines:

- Address registry in `modules/addresses.nix` / `modules/addresses/hosts.nix` feeds ingress vhosts and generated doc tables.
- Two-hop ingress: `yirukou` edge + Authelia, `yifuwuqi` local mTLS on `:24120`.
- Public key store in `secrets/keys/` with `secrets/keys.nix` as the identity registry.
- Hydra builds `hydraJobs`; Forgejo orchestrates; CD deploys from the signed cache.

The foundation is assembled by cherry-picks, not profiles:

- `flake.nix` is composition root and inventory (hosts, packages, leftover VM checks).
- Each `hosts/<name>/` tree has a different file set. Service enablement lives in `services.nix` on some hosts and `configuration.nix` on others.
- `modules/common.nix` indexes `allAddresses.hosts.${hostName}` with no fallback. `yichuang` is intentionally absent from the registry and still imports `common.nix`. Eval failure is unverified; the attr is lazy until a consumer forces `addresses`.
- `packages/` holds derivations, NixOS modules, overlays, patches, and wrappers.
- Desktop identity is split across `host.*`, `desktop.*`, and Home Manager copies.
- Docs generate only the three registry tables. Narrative pages and every `docs/src/plans/*.md` are published as current architecture.

Second QA corrections to the first ranking:

- No finding is Critical on source inspection alone. Reachability and live process identity were not measured.
- GitHub runner shares `nix-builder`. It does not declare `keys/deploy`. Same-UID read of the deploy key is inference.
- Hardening inventory includes `yitaishi`. Completeness skips `yixiaoqing` and `yichuang`. Monitoring scrape/log hosts are only `yifuwuqi` and `yirukou`.
- `docs/src/services/secrets.md` 96–98 says the repo ciphertext is the source of truth. The `yixiaoqing` local-ciphertext rule lives in `secrets/keys.nix` 152–161 and `secrets/scripts/sops/sync-secrets.sh`.
- AdGuard’s nixpkgs unit sets `DynamicUser = true`. The static `users.users.adguardhome` in the `nginx` group is not proof of the runtime user.
- `host.vr` is live (`users/home/common.nix` 9, 29–39). The first core-modules pass called it unread.

Existing related plans stay owners of their topics: [yixiaoqing LUKS2](yixiaoqing-luks-plan.md), [post-quantum encryption](post-quantum-encryption-plan.md), [Caddy migration](caddy-migration-plan.md).

## Decisions

Accepted 2026-12-21:

1. **Profiles over cherry-picks.** Hosts import one role profile (`router`, `server`, `workstation`, `laptop`, `wsl`) plus hardware. Shared baseline stays in one module. `yichuang` uses the `wsl` profile and is not a full gang host.
1. **One host registry.** Configurations, deploy nodes, CD checkboxes, helper scripts, hardening inventory, and monitoring membership derive from the same host list. `yichuang` stays in the flake as a small unused WSL dev box. It is not a deploy, monitoring, or full-registry peer. `common.nix` must not force a full-host `addresses` attr on it.
1. **Import declares options; flags enable.** Every hosted service gets an enable flag. Host `services.nix` is the only enablement file.
1. **`packages/` is artifacts only.** Arr, gateway-failover, and dev-certs modules move under `modules/`. Policy text leaves `packages/`. Drop `packages.default`.
1. **CD and CI share one job contract.** A failed check on a SHA blocks deploy of that SHA. Bot PRs run the same CI as `develop`.
1. **Docs: current vs plan.** Completed or stale plans leave the live book. Runbooks describe the pub store and PQ paths only.
1. **Equivalence first.** Profile wrappers and directory moves keep the same imports until a green render exists. Behavior changes are separate gates.
1. **Stale cleanup keeps files by default.** Drop commented imports and dead comment blocks first. Delete a Nix file only after a consumer search and a user decision. Keep dormant service modules after comments are gone.
1. **Name the risk type.** Every later change states whether it closes code-breakage, security, or both.
1. **Idle desktops stay, inactive stacks stay out of the drv.** Keep niri and GNOME in the tree and check matrix. When a compositor or shell is not active, its packages and patches must not enter the host derivation. Today `modules/desktop/niri.nix` builds `niriSpicy` outside `mkIf`.
1. **SSH planes.** Keep Tailscale SSH where it is enabled. Keep LAN password SSH. Add TOTP on `yirukou`.
1. **LUKS.** Laptop stays owned by [yixiaoqing LUKS2](yixiaoqing-luks-plan.md). Workstation and server disks wait.
1. **Checks live next to the code they cover.** `nix/checks/<kind>/` only lists them. A module imports its own check; cross-host rules with no single owner stay in `nix/checks/eval/` and remaining comments name the contract, never a file path.

## Phases

### Phase 0 — Decide the contracts

- [x] `(User)` Accept or amend Decisions 1–12 and the open questions.
- [x] `(AI)` Record the accepted contracts in this plan. No code change.

### Phase 1 — Stale cleanup, comments and imports only

Low current code-breakage if comments stay comments. Uncommenting some of these later is code-breakage or security. Keep the module files.

- [x] `(AI)` Drop commented dormant-service imports in `hosts/yifuwuqi/services.nix` 23–25, 31–33 and `hosts/yirukou/services.nix` 12, 59–61. Keep `playit-agent`, `localtonet`, `omada-controller`, `terraria`, `nextcloud`, `netdata` files.
- [x] `(AI)` Drop commented WireGuard blocks in `hosts/yitaishi/networking.nix` 2–22, 33–41, 46–52 and `hosts/yixiaoqing/networking.nix` 21, 25–33, 38–44. Uncommenting those blocks today is code-breakage: `addresses` / helpers are undefined.
- [x] `(AI)` Drop other dead comments: `hosts/yixiaoqing/configuration.nix` 50, 81–84, 148; `hosts/yixiaoqing/networking.nix` 7; `hosts/yichuang/configuration.nix` 21 (wrong relative path); `hosts/yifuwuqi/configuration.nix` 57; `hosts/yitaishi/boot.nix` 13, 19–28; `modules/desktop/niri.nix` 20; `modules/desktop/apps.nix` 73, 76; `modules/desktop.nix` 131.
- [x] `(AI)` Remove `.actrc`. It points at missing `.github/workflows/flake-ci.yml`.
- [x] `(AI)` Re-eval desktop and server hosts after comment removal. Expect no behavior change.
- [x] `(AI)` Delete unreferenced files `users/programs/wofi.nix`, `modules/services/spotifyd.nix`, and `modules/services/mariadb.nix`. Keep `modules/desktop/synergy.nix` and `nix/scripts/llama-cache-prune.sh`.
- [x] `(AI)` Keep niri and GNOME files, imports, and checks. Gate inactive compositor packages so they do not enter the host drv.

### Phase 2 — Close high code-breakage gaps

These can fail eval, CI, CD, or operator recovery. Security may also apply; the primary label is code-breakage.

- [x] `(AI)` Keep `hosts/yichuang/` and stop treating it as a full host. `common.nix` must not force a full-host `addresses` attr. Do not add deploy, monitoring, or hardening-completeness membership. Capture current eval first.
- [x] `(AI)` Make CD require the same SHA’s checks, not only `nixos-<host>` + `deploy-<host>`. Evidence: `packages/hydra-bridge/deploy-gate.ts` 1–5, 405–418. Also security: an unchecked SHA can activate.
- [x] `(AI)` Run CI on pull requests, including `bot/auto-maintenance`. Evidence: `.forgejo/workflows/ci.yml` 6–9.
- [x] `(AI)` Re-run auto-maintenance `verify` after agent repair. Widen protected paths to `flake.nix` and the rest of `nix/`. `ci/` and `.forgejo/` are already protected (`ci/auto-maintenance.sh` 14, 127–169). Also security: the bot can edit the flake contract.
- [x] `(AI)` Make modules consume flake packages only; drop inner `callPackage` defaults for `arr`, `hydra-bridge`, `sillytavern`.
- [x] `(AI)` Pin Fluxer, seenix, and `:latest` images (`arr`, `slskd`, Firecrawl, Pinepods, cloudflared, playit-agent, localtonet, omada-controller) via `nvfetcher` / `update-hashes`. `nxd-*` launchers in `packages/wrappers.nix` intentionally stay floating per user decision. Also security: unpinned runtime fetch.
- [x] `(AI)` Rewrite bootstrap to the pub-store + PQ paths. Drop paste-into-`keys.nix` examples (`docs/src/hardware/bootstrap-runbook.md` 153–172). Following the stale runbook can write a `keys.nix` shape the tree no longer reads.
- [x] `(AI)` Document gang vs local ciphertext on the secrets page (`secrets/keys.nix` 152–161; `docs/src/services/secrets.md` 96–98). Copying the gang file onto `yixiaoqing` can break activation.
- [x] `(AI)` Drive hardening completeness from the registry so `yixiaoqing` is not outside the check matrix. Leave `yichuang` out of full-host hardening and monitoring. Keep `yitaishi` off scrape/log hosts: workstation and builder load stay free of nginx, Vector, and process exporters.

### Phase 3 — Close high security gaps

Eval can stay green while these remain. Primary label is security.

- [x] `(AI)` Give `llama-cpp` on `yitaishi` an inbound client allowlist, or bind loopback only. Evidence: `hosts/yitaishi/services.nix` 24–27, `modules/services/ai/llama-cpp.nix` 189–196, `docs/src/services/ai-rocm.md` 124. An inbound allowlist does not block HuggingFace fetch. Reachability was not measured.
- [x] `(AI)` Split runner identity: Forgejo and GitHub runners must not share `nix-builder`. Forgejo currently owns `keys/deploy` (`modules/services/ci/forgejo-runner.nix` 68–76, 196–199). GitHub runner sets `user = "github-runner"` and grants only `tokens/github-runner-nixos` (`modules/services/ci/github-runner.nix` 24–27, 59–63).
- [x] `(AI)` Stop trusting `tailscale0` wholesale on clients; open named ports only (`modules/services/overlay/tailscale.nix` 150–152).
- [x] `(AI)` Tighten `ai-gate` path roots: drop broad `/proc` and `/run`, keep a tiny allowlist (`modules/services/identity/ssh/scripts/ai-gate.sh` 14–15). `/proc/*/environ` readability was not measured.
- [x] `(AI)` Keep LAN password SSH. Add TOTP on `yirukou` (secret stored in persisted `~/.config/google-authenticator/secret` for tmpfs root survival). Evidence: `modules/services/identity/ssh/default.nix` 122–127. TOTP is only on `yifuwuqi` today. Keep Tailscale SSH where enabled.
- [x] `(AI)` Pin router host DNS to local resolvers: drop Quad9 fallbacks from `yirukou` `networking.nameservers`; set WAN `UseDNS = false`. Evidence: `hosts/yirukou/networking.nix` 22–24, `hosts/yirukou/networking/wans.nix` 20 and 38, `modules/addresses/hosts.nix` 596–600. Keep a recovery path so a dead local resolver is not a lockout. `resolver-path` currently covers only `yifuwuqi`.
- [x] `(AI)` Confirm AdGuard’s runtime user before changing ACME group membership. nixpkgs sets `DynamicUser = true`. Declared `users.users.adguardhome` extraGroups `nginx` is not the same claim (`modules/services/ingress/nginx/edge.nix` 64–67).
- [ ] `(User)` Schedule disk encryption on the laptop window owned by [yixiaoqing LUKS2](yixiaoqing-luks-plan.md). Workstation and server disks wait. Repo grep found no `boot.initrd.luks`. Live disks were not inspected.

### Phase 4 — Make the registries agree

- [x] `(AI)` Capture a green eval/render of current hosts.
- [x] `(AI)` Generate or pin CD host lists from `deploy = true`.
- [x] `(AI)` Re-render and compare to the Phase 4 baseline.

### Phase 5 — Introduce profiles without moving files

- [x] `(AI)` Add role profile modules that import today’s à-la-carte set.
- [x] `(AI)` Point each host `configuration.nix` at one profile. Keep hardware, boot, networking, and services files.
- [x] `(AI)` Uniform host file set: `configuration.nix`, `hardware.nix`, `boot.nix`, `networking.nix`, `services.nix`, `storage.nix`. Thin hosts keep thin files.
- [x] `(AI)` Collapse `host.desktopEnvironment` / `desktop.environment` to one identity option, with a read-only alias during migration.
- [x] `(AI)` Home Manager reads keyboard and monitors from `osConfig` when present.

### Phase 6 — Re-home directories

- [x] `(User)` Track file modes before any script moves: `git config core.fileMode true`, then commit the 16 modes that drifted while it was off. With it off, git records every moved or new path as `100644`, and local evals of `.` differ from CI's (`ci/auto-maintenance.sh` and four other scripts are `100644` in Git; `LICENSE` and ten `.nix` files are `100755`). Done 2026-12-21 on `b1043b1`: `core.fileMode` is `true`; `.gitconfig` is gone; the 16 paths match (`git ls-files -s`: scripts `100755`, Nix/`LICENSE` `100644`). Hydra has no eval for `b1043b1` yet (latest `develop` eval is `c73d8df`, id 32). Local vs Hydra toplevel match skipped: all-host `toplevel.drvPath` eval OOMed in the prior session and was not re-run.
- [x] `(AI)` Thin `flake.nix` to inputs, `mkFlake`, and imports. Move host matrix, package catalog, and leftover VM checks under `nix/`. Drop `packages.default`. Hosts and `yijia` live in `nix/hosts.nix`, the package catalog and module exports in `nix/packages.nix`, the VM checks in `nix/checks/integration.nix`. `packages.default` was already gone. Every host toplevel is identical with the `self` registry pin neutralized.
- [x] `(AI)` Split `nix/checks/` into eval / unit / repo / docs / vm / apps. `contracts/` is `eval/`; `unit.nix` + `desktop.nix` are `unit/`; `repo.nix` is `repo/`; `docs.nix` is `docs/`; VM tests from `integration.nix` plus Hydra/confinement fixtures are `vm/`; runCommand app checks plus `packages/ai-policies/check.nix` are `apps/`. Check attrNames match the pre-split baseline. `nix-unit-tests`, `contracts`, `ast-grep`, and `docs-registry-sync` drvPaths evaluated.
- [x] `(AI)` Colocate checks next to the code they cover. Policy contracts live beside their modules (`modules/hardening/contract.nix`, `modules/services/ingress/nginx/contract.nix`, `docs/check.nix`); container IDs go through `pin` in `modules/virtualisation/container-identity.nix`; `nix/checks/<kind>/` only lists them. Comments that pointed at check paths are gone. Check attrNames stay the pre-split 49. `nixfmt`/`statix`/`deadnix`/`nixf-diagnose` passed on touched Nix; `shellcheck`/`shfmt` passed on touched `.sh`. `yifuwuqi` and `yirukou` toplevel evals succeeded. Contracts build skipped: it evaluates every host.
- [x] `(AI)` Group `modules/services/` by ingress, identity, dns, overlay, observe, ci, ai, media, files. Move desktop utilities out of `services/`. `lan-mouse`, `synergy`, `tlp`, and `power-profiles-daemon` are under `modules/desktop/`. `chrony`, `kmscon`, `avahi`, `postgresql`, and `valkey` stay at `modules/services/` (shared host services, not one of those groups). All five host toplevels and `yijia` evaluated. Check attrNames stay 49. `nix flake check` was not run.
- [x] `(AI)` Move Arr / gateway-failover / dev-certs modules out of `packages/`. Keep helper CLIs as packages.
- [x] `(AI)` Split `users/` into accounts, home profiles, session programs, assets, scripts. Root Home Manager is a reduced admin profile, not a `yi` clone. `users/users.nix` moved to `users/accounts/default.nix`; `home/`, `programs/`, `assets/`, and `scripts/` already matched those buckets. `users/home/root.nix` imports shell, git, and ssh only. `nixfmt`/`deadnix`/`statix` passed on the touched Nix files. `nix eval .#nixosConfigurations.yichuang.config.users.users.yi.uid` returned `1000`.
- [x] `(AI)` Split `secrets/scripts/` into identity, sops, disk, pki, ci. Identity: host/user/age/register scripts. Sops: `setup-sops`, `sync-secrets`. Disk: `bootstrap-disk`. Pki: mTLS lib and commands. Ci: `ensure-ci-key`, `ensure-hydra-keys`. Command names unchanged. `nixfmt`/`deadnix`/`statix` passed; `nix build --no-link .#secrets` produced `/nix/store/gxwa7lf8pwjzq3yzp4ngkyqpw0xbbb5c-secrets`.
- [x] `(AI)` One theme argument for NixOS and Home Manager. `nix/hosts.nix` passes `theme` (`modules/theme.nix`) in `specialArgs` and `homeConfigurations.yijia.extraSpecialArgs`; `modules/home-manager.nix` (NixOS-integrated Home Manager) and `nix/devshell.nix` pass the same import as `theme`. Modules read `theme` instead of importing `theme.nix`. `packages/typst` still imports the file as a package. Evals: yijia and yichuang zsh highlight `fg=#2f2b3b`; yixiaoqing `stylix.base16Scheme.base03` `2f2b3b`, scheme `yimoka`.

### Phase 7 — Docs and operator truth

- [x] `(AI)` Stop publishing stale plan current-state as live architecture (`docs/build.sh` appends every `plans/*.md`). Update or unpublish the PQ plan Current state and the SillyTavern TTS model table.
- [x] `(AI)` Add a users/Home Manager chapter. Docs README already names `users/` as source of truth.
- [x] `(AI)` Align secrets example/docs with dormant services. Those modules stay in tree.

### Phase 8 — Enable flags

- [x] `(AI)` Stop hosted service modules from enabling on import. Host `services.nix` sets the flag; the module body is `mkIf` that flag. `valkey`, Authelia, the GitHub runner, and the Forgejo runner use `yi.services.*.enable` because a submodule cannot be gated on its own `enable`. Dormant modules stay off until their flag is set. VM fixtures that import NFS, nginx, Loki, or Vector set the new flags. `secrets/test.nix` sets `services.postgresql.enable`.

## Rollout order

1. Phase 0 decisions. Done.
1. Phase 1 comment cleanup, named file deletes, then eval.
1. Phase 2 code-breakage gaps, one gate at a time. User runs rebuilds/activation.
1. Phase 3 security gaps, one gate at a time.
1. Phase 4 registry contracts, with a green render before and after.
1. Phase 5 profiles, still behavior-preserving.
1. Phase 6 directory moves, one tree per change.
1. Phase 7 docs after the contracts they describe are true.
1. Phase 8 enable flags, then the user deploys.

Hosts touched by Phase 2–3: `yichuang` (registry/eval), `yitaishi` (llama.cpp, Tailscale trust), `yifuwuqi` (runners, CD, LAN SSH), `yirukou` (DNS, LAN SSH). Phase 4–6 touch every host’s eval. Acceptance: eval contracts for options, rendered artifacts for generation, existing VM checks for behavior, live observation only after the user deploys.

## Open questions

Resolved 2026-12-21:

- `yichuang` stays as a small unused WSL dev box, not a full host.
- Keep Tailscale SSH where enabled.
- Keep LAN password SSH; add TOTP on `yirukou`.
- Drop `packages.default`.
- Keep niri and GNOME; inactive stacks must not enter the host drv.
- Delete `wofi.nix`, `spotifyd.nix`, `mariadb.nix`. Keep `synergy.nix` and `llama-cache-prune.sh`.
- Keep dormant service modules.
- LUKS stays on the laptop plan; workstation and server wait.

Still open:

- `(User)` LUKS window, owned by [yixiaoqing LUKS2](yixiaoqing-luks-plan.md). Workstation and server disks wait. `yixiaoqing` SSH timed out on the Phase 6 activation check.
