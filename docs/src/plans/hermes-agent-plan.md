# Hermes Agent: TUI and WebUI Plan

## Status: IN PROGRESS — code written 2026-12-02. Left: `flake.lock` update (User), final fmt/flake check (AI), deploy and acceptance (Phase 5)

## Objective

Add Hermes Agent (NousResearch) on `yifuwuqi` with two clients sharing one `HERMES_HOME` (sessions, memory, skills):

- **TUI**: `hermes --tui`, run on `yifuwuqi`.
- **WebUI**: the upstream Webapp served by the gateway, reached at `hermes.aset.love` through the yirukou ingress behind Authelia.

## Current state

- No Hermes code, nixpkgs package, or flake input exists in the repo.
- Upstream ships `nixosModules.default` (`services.hermes-agent`), per the [Nix setup docs](https://hermes-agent.nousresearch.com/docs/getting-started/nix-setup):
  - `settings` renders to `config.yaml`; `environmentFiles` merge into `$HERMES_HOME/.env`.
  - `addToSystemPackages` puts `hermes` on PATH and exports `HERMES_HOME` system-wide.
  - `settings.webapp = { enabled; host; port; }` makes the gateway serve the prebuilt Webapp.
  - The flake and module are best-effort (Tier 2).
- Per the [TUI docs](https://hermes-agent.nousresearch.com/docs/user-guide/tui), the TUI attaches to the gateway only over loopback `/api/ws` with a single-use ticket, so it must run on `yifuwuqi`.
- Repo patterns reused: `proxiedServices` in `modules/services/proxy-vhosts.nix`, the service registry in `modules/addresses/hosts.nix`, `sops.templates` as in `modules/services/opencode.nix`, and the model registry in `modules/services/ai/models.nix` (`ornith-1.5-9b-uncensored` on `yifuwuqi`: tools, reasoning, 64k; llama-cpp port 11436).

## Decisions

1. **Upstream module, native mode.** Hardened systemd unit, no Docker.

1. **WebUI via the dashboard** (`backend.mode = "dashboard"`, `127.0.0.1:24020`), not `settings.webapp`: a no-sign-in Webapp admits only a browser holding a one-use link whose connection belongs to the Hermes OS user, and `webapp.public_url` forces a Hermes sign-in. The loopback dashboard has no sign-in; it admits only its own loopback Host/Origin, so the local ingress rewrites both (`loopbackOrigin` in `proxiedServices`).

1. **TUI on `yifuwuqi`** via SSH; `addToSystemPackages = true` shares `HERMES_HOME`, and `yi` joins the `hermes` group.

1. **Models**: default `ornith-1.5-9b-uncensored` at `http://127.0.0.1:11436/v1` (name from `ai.defaultModels`, `context_length` pinned to 65536; Hermes refuses local endpoints under 64k); `fallback_providers` = DeepSeek `deepseek-flash` via `tokens/deepseek` in a `sops.templates."hermes.env"` (`DEEPSEEK_API_KEY=...`).

1. **Auth**: the yirukou Authelia gate (2FA) is the only sign-in; Hermes runs without one. This deliberately bypasses upstream's guard against using the loopback session token through a proxy. Compensating control: an nftables rule in `hermes.nix` rejects connections to `127.0.0.1:24020` from every uid except root, nginx, `hermes` and `yi`, so other local services cannot take the injected session token. Residual risk, accepted: the Host/Origin rewrite disables the dashboard's cross-origin checks, so XSS in another `*.aset.love` app running in a browser logged in to Authelia could reach the Hermes terminal. Upstream's `dashboard.public_url` + `basic_auth` would close it but needs a stored password hash.

1. **Package override for patchelf.** Upstream `pm-packages.nix` patches `pkgs.patchelf` for 0.19.2, but nixpkgs' `patchelf` is 0.15.2 (patch hunks fail; first yifuwuqi switch broke). `hermes.nix` rebuilds `pmPackages` with `patchelfUnstable` (0.19.2, already carries the fix) standing in unpatched and overrides `services.hermes-agent.package`. Drop it once upstream or nixpkgs fixes this.

1. **Isolation.** Hermes runs shell tools as its own user, so `hermes-agent` and `hermes-backend` carry the `systemdHardening` baseline minus the agent exceptions (`hermesMinus` in `modules/hardening.nix`), `/home`, `/mnt` and `/root` are `InaccessiblePaths` (not `ProtectHome`, which would hide `/run/user` and break cron), and the `hermes-egress` nftables table (uid/gid 348, pinned) rejects that uid's traffic to every private, loopback and tailnet range except DNS, the dashboard port and the model endpoint. Consequence: Hermes tools cannot reach LAN services (e.g. searxng, firecrawl); allow them one port at a time in `hermes.nix` if wanted.

## Phases

### Phase 1 — Flake input

- [x] (AI) Add the `hermes-agent` input to `flake.nix` and `inputs.hermes-agent.nixosModules.default` to `yifuwuqi`'s modules.
- [ ] (User) `nix flake lock` (the lock must match `flake.nix`, which keeps `nixpkgs.follows`).

### Phase 2 — Registry and ingress

- [x] (AI) `hermes` service entry under `yifuwuqi` in `modules/addresses/hosts.nix` (domain `hermes.${baseDomain}`, port 24020).
- [x] (AI) `hermes` entry in `proxiedServices` (`longTimeouts`, `bodySize`, `loopbackOrigin`).

### Phase 3 — Service module

- [x] (AI) `modules/services/ai/hermes.nix` (service, dashboard backend, models, sops env template, `hermes` group), imported from `hosts/yifuwuqi/services.nix`.
- [x] (AI) `defaultModelIds.hermes` in `modules/services/ai/models.nix`.

### Phase 4 — Verify

- [x] (AI) `deadnix`, `statix check`; eval `yifuwuqi` and `yirukou` toplevel drvPaths (with `--no-write-lock-file`).
- [ ] (AI) After the lock: rerun `nix fmt -- --fail-on-change` (the first run reformatted `hermes.nix`) and `nix flake check --no-build`.

### Phase 5 — Deploy and acceptance

- [ ] (User) Deploy `yifuwuqi`, then `yirukou`.
- [ ] (AI) `ai-ssh yifuwuqi systemctl status hermes-agent hermes-backend` and their journals.
- [ ] (AI) Isolation: as `hermes`, `/home` is absent, `curl` to a LAN/loopback port other than 24020/11436 is rejected, and a tool call (terminal PTY, cron job) still works.
- [ ] (User) Open `https://hermes.aset.love`, pass Authelia, send a chat.
- [ ] (User) `ssh yifuwuqi`, `hermes --tui`; the dashboard session is listed.
- [ ] (AI) Retire this plan.

## Rollout order

Phases 1–4 land in one change set. Deploy `yifuwuqi` first (service and local vhost), then `yirukou` (public vhost).

## Open questions

- **Host/Origin rewrite**: confirm at deploy that the dashboard page and its chat WebSocket work through the rewritten loopback `Host`/`Origin`, and that `hermes --tui` as `yi` still attaches under the loopback-port rule.
- **Context fit**: if ornith-9b's 64k is too small for Hermes's system prompt plus tools, switch to `smaug-27b` on `yitaishi` (reachable only while it is up).
