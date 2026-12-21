# CI And Binary Cache

This page walks through the first-time setup of the self-hosted Hydra CI and signed Harmonia binary cache pipeline on `yifuwuqi` (with optional remote builder `yitaishi`).

**Prerequisites:**

- A server (`yifuwuqi`) running NixOS with SOPS PQ age identity at `/persist/keys/sops/age-pq.key`
- DNS pointing `forgejo.<domain>`, `hydra.<domain>`, and `nix-cache.<domain>` to `yirukou`

## Configuration Sources

| Component                         | File                                                                                 |
| --------------------------------- | ------------------------------------------------------------------------------------ |
| Domains, ports, builder weights   | `modules/addresses/hosts.nix` (under `yifuwuqi.services` & `hosts.*.nixBuild`)       |
| Forgejo server                    | `modules/services/ci/forgejo.nix`                                                    |
| Forgejo Actions runner            | `modules/services/ci/forgejo-runner.nix`                                             |
| Hydra coordinator + Harmonia      | `modules/services/ci/hydra/coordinator.nix`                                          |
| Remote Hydra builder (`yitaishi`) | `modules/services/ci/hydra/builder.nix`                                              |
| Client cache trust (all hosts)    | `modules/services/ci/hydra/cache-client.nix` (enabled in `modules/nix-settings.nix`) |
| Hydra bridge CLI (TypeScript)     | `packages/hydra-bridge/`                                                             |
| Reverse proxy (nginx + Authelia)  | `modules/services/ingress/nginx/{edge,local-ingress,proxy-vhosts}.nix`               |

Active endpoints:

| Endpoint              | Access              | Service                                       |
| --------------------- | ------------------- | --------------------------------------------- |
| `forgejo.aset.love`   | LAN/VPN + Authelia  | Git forge & Actions UI                        |
| `hydra.aset.love`     | LAN/VPN + Authelia  | Hydra CI UI & live WebSocket logs (`/ws`)     |
| `nix-cache.aset.love` | LAN/VPN (read-only) | Isolated Ed25519-signed Harmonia binary cache |

## Secret Inventory

SOPS secrets in `secrets/secrets.yaml`:

| Secret                          | Purpose                                                                   | How to obtain                                                     |
| ------------------------------- | ------------------------------------------------------------------------- | ----------------------------------------------------------------- |
| `tokens/hydra-builder`          | Bearer token authenticating `hydra-builder` gRPC over Tailscale           | `bash secrets/scripts/ci/ensure-hydra-keys.sh` on `yifuwuqi`      |
| `tokens/hydra-webhook`          | Optional signed Gitea webhook secret in `hydra-webhook.conf`              | `bash secrets/scripts/ci/ensure-hydra-keys.sh` on `yifuwuqi`      |
| `tokens/hydra-admin-password`   | Password for Hydra `admin` user (`hydra-bootstrap-admin` / jobset sync)   | `bash secrets/scripts/ci/ensure-hydra-keys.sh` on `yifuwuqi`      |
| `tokens/hydra-trigger-password` | Password for least-privilege `forgejo-trigger` (`eval-jobset` only)       | `bash secrets/scripts/ci/ensure-hydra-keys.sh` on `yifuwuqi`      |
| `keys/nix-cache-signing`        | Ed25519 private signing key for `harmonia` (`secrets/keys/nix-cache.pub`) | `bash secrets/scripts/ci/ensure-hydra-keys.sh` on `yifuwuqi`      |
| `tokens/forgejo-runner`         | Forgejo runner registration token                                         | Forgejo Admin → Actions → Runners                                 |
| `tokens/github-runner-nixos`    | Registers the self-hosted GitHub runner                                   | GitHub Repo Settings → Actions → Runners → New self-hosted runner |

GitHub Actions repository secrets:

| Secret          | Purpose                                                |
| --------------- | ------------------------------------------------------ |
| `FORGEJO_TOKEN` | Lets the mirror trigger workflow sync the Forgejo repo |

## Provision Secrets

As `root` (`su -`) on `yifuwuqi` from `/home/yi/the.files/nixos`:

```bash
bash secrets/scripts/ci/ensure-hydra-keys.sh
```

The script is idempotent (preserves existing keys unless `--rotate` is passed), writes only the public key to `secrets/keys/nix-cache.pub`, and syncs `/persist/keys/sops/secrets.yaml`. Copy `secrets/secrets.yaml` to `/persist/keys/sops/secrets.yaml` on `yitaishi` before enabling `yi.services.hydra.builder.enable = true`.

## First Deploy & Verification

1. Deploy `yirukou`, `yifuwuqi`, and `yitaishi`.

1. Verify services on `yifuwuqi`:

   ```bash
   systemctl status \
     hydra-server hydra-evaluator hydra-queue-runner hydra-builder hydra-ws \
     hydra-notify hydra-send-stats hydra-bootstrap-admin hydra-sync-jobsets \
     harmonia hydra-cache-sync.timer postgresqlBackup-hydra.timer \
     forgejo forgejo-runner-yifuwuqi
   ```

1. Verify both builders registered in the queue runner:

   ```bash
   curl -sf http://127.0.0.1:24206/status | jq '{machinesTotal: .queueRunner.machinesTotal, hosts: (.machines | keys)}'
   ```

1. Verify the signed cache endpoint:

   ```bash
   curl -sf https://nix-cache.aset.love/nix-cache-info
   ```

1. Push to `develop` (or run `.forgejo/workflows/ci.yml` via `workflow_dispatch`):

   - `Audit` runs `flake-checker` and `trivy fs`.
   - `Hydra` triggers `nixos:develop`, awaits exact-SHA evaluation & builds, and prints the per-job table with `https://hydra.aset.love/build/<id>` links.
   - `hydra-cache-sync.timer` indexes retained closures into `/var/lib/nix-cache/db.sqlite`.
   - Manual `.forgejo/workflows/cd.yml` (`dry` / `switch` / `boot`) gates every host on Hydra + Ed25519-verified closures with zero compilation.

## Troubleshooting

- **Missing jobs due to evaluator memory cap:** Check `https://hydra.aset.love/eval/<id>/errors`; `evaluator_workers * evaluator_max_memory_size` in `modules/services/ci/hydra/coordinator.nix` (`2 * 4608 MiB = 9 GiB`) must stay within `hydra-evaluator.service`'s `MemoryHigh`/`MemoryMax` (`10G`/`12G`).
- **CI queued with no active builder:** Check `http://127.0.0.1:24206/status` for `hasCapacity` and `storeFreePercent`, and confirm a `hydra-builder` is connected (`machinesTotal`). Hydra's builder default disables a host below 10% free space, which is ~91 GiB on `yifuwuqi`'s 915 GiB root; the builders use 5% (~46 GiB on `yifuwuqi`), and `yifuwuqi`'s queue runner keeps `minimumDiskFree = 20` GiB as the hard stop. `yitaishi` has no queue runner and relies on its 5% root threshold; it is off overnight, so the `yifuwuqi` fallback must stay eligible. `nh clean` only reclaims unrooted store paths: retained Hydra evaluations are GC-rooted, and `/persist/media` dominates `yifuwuqi`'s usage, so run GC after the 02:15/14:15 `hydra-update-gc-roots` prune rather than expecting one pass to free tens of GiB.
- **Runner misses updated `hydra-bridge` CLI:** `forgejo-runner-yifuwuqi.service` sets `restartIfChanged = false` so self-deploys never kill in-flight CD jobs; run `systemctl restart forgejo-runner-yifuwuqi.service` as `root` when idle after `hydra-bridge` changes.
- **Unindexed host store path returns `404`:** Expected — `harmonia` serves only CI-approved closures indexed into `/var/lib/nix-cache/db.sqlite` by `hydra-cache-sync.service`.
