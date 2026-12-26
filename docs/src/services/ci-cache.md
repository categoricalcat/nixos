# CI And Binary Cache

This page walks through the first-time setup of the self-hosted Forgejo Actions matrix CI and isolated signed Harmonia binary cache pipeline on `yifuwuqi` (with optional `ssh-ng` remote builder `yitaishi`).

**Prerequisites:**

- A server (`yifuwuqi`) running NixOS with SOPS PQ age identity at `/persist/keys/sops/age-pq.key`
- DNS pointing `forgejo.<domain>` and `nix-cache.<domain>` to `yirukou`

## Configuration Sources

| Component                        | File                                                                                |
| -------------------------------- | ----------------------------------------------------------------------------------- |
| Domains, ports, builder weights  | `modules/addresses/hosts.nix` (under `yifuwuqi.services` & `hosts.*.nixBuild`)      |
| Forgejo server                   | `modules/services/ci/forgejo.nix`                                                   |
| Forgejo Actions runner           | `modules/services/ci/forgejo-runner.nix`                                            |
| Isolated Harmonia binary cache   | `modules/services/ci/nix-cache.nix`                                                 |
| Native `ssh-ng` remote builds    | `modules/distributed-builds.nix`                                                    |
| Client cache trust (all hosts)   | `modules/services/ci/nix-cache-client.nix` (imported by `modules/nix-settings.nix`) |
| CI bridge CLI (TypeScript)       | `packages/ci-bridge/`                                                               |
| Reverse proxy (nginx + Authelia) | `modules/services/ingress/nginx/{edge,local-ingress,proxy-vhosts}.nix`              |

Active endpoints:

| Endpoint              | Access              | Service                                       |
| --------------------- | ------------------- | --------------------------------------------- |
| `forgejo.aset.love`   | LAN/VPN + Authelia  | Git forge & Actions matrix UI                 |
| `nix-cache.aset.love` | LAN/VPN (read-only) | Isolated Ed25519-signed Harmonia binary cache |

## Secret Inventory

SOPS secrets in `secrets/secrets.yaml`:

| Secret                   | Purpose                                                                   | How to obtain                                                   |
| ------------------------ | ------------------------------------------------------------------------- | --------------------------------------------------------------- |
| `keys/nix-cache-signing` | Ed25519 private signing key for `harmonia` (`secrets/keys/nix-cache.pub`) | `bash secrets/scripts/ci/ensure-nix-cache-key.sh` on `yifuwuqi` |
| `tokens/forgejo-runner`  | Forgejo runner registration token                                         | Forgejo Admin → Actions → Runners                               |

## Provision Secrets

As `root` (`su -`) on `yifuwuqi` from `/home/yi/the.files/nixos`:

```bash
bash secrets/scripts/ci/ensure-nix-cache-key.sh
```

The script is idempotent (preserves the existing key unless `--rotate` is passed), writes only the public key to `secrets/keys/nix-cache.pub`, and syncs `/persist/keys/sops/secrets.yaml`.

## First Deploy & Verification

1. Deploy `yirukou`, `yifuwuqi`, `yitaishi`, and `yixiaoqing`.

1. Verify services on `yifuwuqi`:

   ```bash
   systemctl status harmonia nix-cache-init forgejo forgejo-runner-yifuwuqi
   ```

1. Verify `ssh-ng` remote builder timeouts (must resolve `connecttimeout 3` / `requesttty false` for `nix-builder`, `connecttimeout 10` for interactive users):

   ```bash
   ssh -G -l nix-builder yitaishi | grep -E '^(connecttimeout|serveralive|requesttty|batchmode|identityfile) '
   ssh -G yi@yitaishi | grep -E '^(connecttimeout|requesttty) '
   ```

1. Verify the signed cache endpoint:

   ```bash
   curl -sf https://nix-cache.aset.love/nix-cache-info
   ```

1. Push to `develop` (or run `.forgejo/workflows/ci.yml` via `workflow_dispatch`):

   - `Audit` runs `flake-checker` and `trivy fs`.
   - `Eval` runs `ci-bridge eval` (`nix-eval-jobs`, upstream pre-substitution, local DB filter, per-run GC roots) and emits the compact matrix of uncached jobs.
   - Each uncached job runs in its own `Build <job>` matrix cell (offloading to `yitaishi` when reachable, or falling back to a 2-slot `flock` local build on `yifuwuqi`).
   - `Publish Cache` (pushes/dispatches on `main`/`develop` only) runs `ci-bridge publish` under `/var/lib/nix-cache/.publish.lock`, updating `/var/lib/nix-cache/{db.sqlite,ledger.json}` and `/nix/var/nix/gcroots/nix-cache/`.
   - Manual `.forgejo/workflows/cd.yml` (`dry` / `switch` / `boot`) gates every host on `/var/lib/nix-cache/ledger.json` + Ed25519-verified closures with zero compilation.

## Troubleshooting

- **Missing jobs or OOM during `Eval`:** `nix-eval-jobs` runs inside `forgejo-runner-yifuwuqi.service` (`MemoryHigh = 9G`, `MemoryMax = 11G` in `hosts/yifuwuqi/oom.nix`) with `--workers 2 --max-memory-size 4608` and is serialized against `ci/auto-maintenance.sh` via `/var/lib/nix-builder/eval.lock`.
- **Runner misses updated `ci-bridge` CLI:** `forgejo-runner-yifuwuqi.service` sets `restartIfChanged = false` so self-deploys never kill in-flight CD jobs; run `systemctl restart forgejo-runner-yifuwuqi.service` as `root` when idle after `ci-bridge` or runner changes.
- **Unindexed host store path returns `404`:** Expected — `harmonia` serves only CI-approved closures indexed into `/var/lib/nix-cache/db.sqlite` by `ci-bridge publish` from `main`/`develop` runs.
