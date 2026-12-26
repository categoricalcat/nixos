# Beelink SER10 MAX Onboarding and Gang Service Split Plan

Status: Proposed. Hardware purchased 2026-12-25 (Amazon BR `B0GSZ2SHB7`, ETA 2027-01-29 to 2027-02-11); hostname and final wave scope pending user review. Replaces the retired `docs/src/hardware/new-compute-host-research.md`.

## Objective

Onboard the Beelink SER10 MAX (Ryzen AI 9 HX 470, 64 GB DDR5-5600, 1 TB NVMe, Radeon 890M, 10GbE) as a second 24/7 gang server, balance CPU/RAM/disk/GPU utilization across `yifuwuqi` and the new host (`<ser10>`), eliminate `yifuwuqi`'s OOM and QLC write stalls, isolate modded Minecraft's 50 ms tick budget from GPU SMU power arbitration and build bursts, and upgrade 24/7 local inference from dense 9B/12B models to sparse MoE models (`qwen4-35b-a3b` + `gemma-4-26b-a4b`).

## Current state

### Purchased hardware (vendor spec + independent teardown, unverified on delivered unit)

- **SKU**: Beelink SER10 MAX (`HX 470 / 64 GB / 1 TB`), Amazon BR `B0GSZ2SHB7` (R$ 17.998,90, seller *Elite Tecnológico*). Amazon copy errors ("LPDDR5", "RDNA3", "SER9") conflict with Beelink's spec page and Tom's Hardware's teardown.
- **CPU / GPU**: AMD Ryzen AI 9 HX 470 (Gorgon Point, 4× Zen 5 up to 5.2 GHz + 8× Zen 5c = 12C/24T, 36 MB cache, ~54 W sustained / ~64 W boost); Radeon 890M (16 CU RDNA 3.5 `gfx1150`, up to 3.1 GHz, 4 GiB default BIOS carve-out); XDNA 2 NPU (55 TOPS, unused by `llama.cpp` Vulkan).
- **Memory & storage**: 2×32 GB DDR5-5600 SO-DIMMs (socketed, 89.6 GB/s theoretical bandwidth, ~60 GiB Linux-visible); 2× M.2 2280 PCIe 4.0 x4 (1 TB installed, 1 slot free).
- **Networking**: 1× 10GbE RJ45 (**Marvell AQtion AQC113**, `1d6a:04c0`, `atlantic` driver), M.2 2230 Intel Wi-Fi 6 / BT 5.2.
- **Reported AQC113 defect (third party, one unit)**: On NixOS 26.05 (kernels 7.1.7/7.2.1, BIOS `V102`, AQC113 fw `1.5.45`), idle→burst single-core CPU ramps while receiving LAN traffic hung the NIC (`atlantic: Boot code hanged`) until a PCI remove+rescan (~50 s); that author's workaround is `powerManagement.cpufreq.max = 4500000;` ([`oloflarsson/beelink-ser10max-aqc113-hang`](https://github.com/oloflarsson/beelink-ser10max-aqc113-hang/blob/main/FINDINGS.md)). A [Beelink forum thread](https://bbs.bee-link.com/d/11812-challenges-with-marvell-awion-10g-ethernet-connection) reports AQC113 disconnects on Windows but does not establish the same trigger. Neither is verified on our unit.

### Existing gang state (observed / repository facts)

- **`yifuwuqi`** (Beelink EQR6, Ryzen 9 6900HX 8C/16T, 24 GB DDR5-4800 76.8 GB/s, 19.3 GiB Linux-visible with 4 GiB 680M carve-out, 915 GiB Crucial P3 Plus QLC at **807 GiB / 93% used, 63 GiB free**, empty 2nd M.2 slot, 2× GbE `eno1` + `enp4s0`):
  - Currently hosts every central service: Control Plane (PostgreSQL 18 `{authelia, grafana, forgejo, hydra}`, Valkey `{db1: searxng, db2: authelia}`, Authelia, Prometheus, Loki, Grafana, Homepage, Cockpit, Cloudflared, secondary DNS stub, `enp4s0` fallback uplink + `192.168.0.1/32` Tailscale subnet router), Media/Arr (Jellyfin using 680M VCN, Seerr, Radarr/Sonarr/Lidarr/Readarr/Bazarr/Prowlarr/Recyclarr, Pinepods, Gluetun + qBittorrent/slskd/soularr/FlareSolverr/torrent-indexer; 481 GiB `/persist/media`), Files (`nfs-server`, `webdav`, `docs` + watcher; 87 GiB `/home` + `/srv`), CI/Build (`forgejo`, `forgejo-runner`, `hydra` coordinator/evaluator/local builder, `harmonia`), AI stack (`llama-cpp` on 680M, `sillytavern`, `opencode`, `dsh`, `searxng` + `tor`, `firecrawl` 5 containers), `workd` (ports 3000/6006), and sibling `mc-aset-loveland` (Fabric MC 26.3, 8 GiB heap / 10 GB cap, 12-thread Distant Horizons, manual compose).
  - Observed bottlenecks: 3–12 h/day with \<1 GiB free RAM; unclean OOM reboot 2026-12-21 (`nix-eval-jobs` + client `nix eval`, mitigated by `hosts/yifuwuqi/oom.nix`); 491 min >10% CPU runqueue stall (peak 97.4%); 119 min >80% NVMe busy with 445 ms write latency on QLC; 4.84 TiB/30d writes; live-verified SMU power arbitration clamping CPU cores to ~400 MHz during concurrent CPU + 680M GPU load (`docs/src/hosts/yifuwuqi.md` §1.1); `eno1`/`enp4s0` link-speed regression to 100 Mb/s (verify physical link).
- **`yitaishi`** (Ryzen 7 7700X, 32 GiB DDR5-5600, RX 7900 XTX 24 GiB GDDR6 960 GB/s; off 9–10 h nightly): remote Hydra builder (`speedFactor = 360`), `llama-cpp` (`qwen4-35b-a3b` observed 111.2 tok/s no-MTP, `cyrogen-vesper-31b-uncensored` 34.6 tok/s, `muse-glimmer-1.5`), `sd-cpp` (`noobai`).
- **Single-host codebase couplings** (flagged by code-quality audit):
  - `modules/services/ingress/nginx/proxy-vhosts.nix` (`mkRemoteVhosts`, `mkAuthGate`), `modules/services/ingress/mtls/default.nix` (single `peer` string, single `upstreamTls`), and `modules/services/ingress/nginx/contract.nix` (`ingressAllowlist`, `authGate`) assume one local-ingress backend host (`yifuwuqi`).
  - Host-local service modules hardcode `allAddresses.hosts.yifuwuqi` instead of `addresses` (`postgresql.nix`, `forgejo.nix`, `forgejo-runner.nix`, `hydra/coordinator.nix`, `authelia.nix`, `webdav.nix`, `sillytavern/default.nix`).
  - Cross-host consumers hardcode `"yifuwuqi"` instead of deriving host ownership from `modules/addresses.nix` (`hydra/builder.nix`, `hydra/cache-client.nix`, `nfs/client.nix`, `users/home/mcp.nix`, `users/programs/opencode.nix`, `modules/services/ai/models.nix`, `modules/services/ai/dsh/patch.nix`, `modules/desktop/web-apps.nix`, `nix/checks/eval/ai.nix`).
  - Monitoring scrape & disk-usage couplings: `modules/services/observe/monitoring/prometheus.nix:164-175` scrapes `hydra-queue-runner`, `hydra-notify`, and `nix-cache` on central-host loopback only; `modules/addresses/monitoring.nix:264` and `modules/services/observe/monitoring/exporters.nix:63` run `postgres` exporter on `centralHost` only; `hosts/yifuwuqi/services.nix:210-229` pins `disk-usage.paths` for `/home`, `/srv/shares/share`, `/var/lib/hydra`, `/var/lib/nix-cache`, and Forgejo state.

## Decisions

### 1. Service partition invariants and target topology (Split X)

Partitioning the gang's 24/7 service clusters across `H = { yifuwuqi, <ser10> }` must satisfy three hard invariants (`I1`, `I2`, `I4`) and one sizing target (`I3`):

- **`I1` (Physical NIC anchor)**: `enp4s0` fallback uplink + `192.168.0.1/32` Tailscale subnet router and secondary LAN DNS stub remain on `yifuwuqi` (2 NICs vs 1 NIC on `<ser10>`).
- **`I2` (Zero cross-host Unix-socket / local-FS cuts)**: Co-locate every tight IPC/filesystem component — PostgreSQL unix socket with its DB consumers, Valkey unix socket with its DB consumers, Harmonia with Hydra's `/nix/store`, Firecrawl with SearXNG, Arr/Jellyfin with `/persist/media`, and `opencode`/`dsh`/`workd`/`docs-watcher` with `/home/yi/the.files`.
- **`I3` (RAM target, not a guarantee)**: Expected concurrent working set stays below 85% of Linux-visible RAM per host without relying on zram swap. `<ser10>` misses it if every peak coincides (see the RAM row), so its per-service caps and `systemd-oomd` must decide what dies first.
- **`I4` (Real-time latency isolation)**: Modded Minecraft (50 ms tick budget; target p95 MSPT \<40 ms) must not share an APU SMU power envelope or UMA bus with `llama-cpp` (`docs/src/hosts/yifuwuqi.md` §1.1), nor share CPU runqueue / QLC write saturation with `workd`, `rustc`, or Nix builds.

**Chosen partition — Split X (two-plane split; chosen by the invariants, no cut size was computed):**

| Dimension             | `yifuwuqi` (8C/16T 6900HX, ~22.8 GiB usable w/ 512 MiB UMA, 1 TB + empty M.2, 2× NIC)                                                                                                                                                                                                                                                                    | `<ser10>` (12C/24T HX 470, ~60 GiB usable, Radeon 890M, 1 TB + empty M.2, 1× 10GbE)                                                                                                                                                                                                                                                                                      |
| --------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| **Role**              | **Control Plane + Media/Storage + Real-Time Minecraft**                                                                                                                                                                                                                                                                                                  | **Compute Plane: 24/7 AI + Agents + Dev/`workd` + Files + CI/Build**                                                                                                                                                                                                                                                                                                     |
| **Services**          | PostgreSQL (`authelia`, `grafana`), Valkey (`db2: authelia`), Authelia, Prometheus (`centralHost`), Loki, Grafana, Homepage, Cockpit, Cloudflared, secondary DNS stub, `enp4s0` failover; Jellyfin (680M VCN), Seerr, Arr×6, Recyclarr, Pinepods, Gluetun + 4; **Minecraft (`mc-aset-loveland`)** (`remoteBuilder = false`)                              | `llama-cpp` (`qwen4-35b-a3b`, `gemma-4-26b-a4b` RP); `sillytavern`, `opencode`, `dsh`, `searxng` + `tor` + local Valkey (`db1`), `firecrawl`×5; `workd` (ports 3000/6006), `/home/yi/the.files`, `nfs-server`, `webdav`, `docs` + watcher; PostgreSQL (`forgejo`, `hydra`), `forgejo`, `forgejo-runner`, `hydra` coordinator/evaluator/builder, `harmonia` (`nix-cache`) |
| **Steady / peak RAM** | Observed group peaks: 4.6 GiB services (still counting Forgejo and Firecrawl) + 9.5 GiB MC = **14.1 GiB** (62% of 22.8 GiB). A local build breaks this: `nix-daemon` may add 8G of RAM (22.1 GiB), and `MemoryMax` does not limit zram (group peak 23.7 GiB RAM + zram, 2026-12-24/25). Phase 5 caps it at 5G RAM (19.1 GiB, 84%) and also caps its swap | Estimate: \<=24 GiB Qwen4 `UD-IQ4_XS` + 18.4 GiB observed `workd`/Node peak = **~42 GiB** (target 51 GiB). Worst case adds `rustc` 4.7 GiB, `hydra-evaluator` 12G and `nix-daemon` 8G = **~67 GiB, over physical RAM**, before the runner, agents and services                                                                                                           |
| **Disk**              | Estimate: ~550 GiB / 915 GiB (**~60%**, down from 93% once `/nix` cache, `/home`, and LLM cache leave; only the 87 GiB `/home` + `/srv` share is measured)                                                                                                                                                                                               | Estimate: ~300–370 GiB / 930 GiB (**~35–40%**)                                                                                                                                                                                                                                                                                                                           |
| **GPU**               | Radeon 680M: Jellyfin VA-API VCN only (expected light load; SMU effect on MC during a transcode is unmeasured, test in Phase 3)                                                                                                                                                                                                                          | Radeon 890M: Vulkan RADV for 24/7 sparse MoE inference                                                                                                                                                                                                                                                                                                                   |
| **Cross-host links**  | No Unix-socket or local-filesystem dependency crosses hosts. Network links that do: mTLS Prometheus scrape, mTLS Vector→Loki push, `yirukou` edge proxy, client NFS/Tailscale, and Homepage tiles for moved services (Decisions §3)                                                                                                                      | Same                                                                                                                                                                                                                                                                                                                                                                     |

- **Why not co-host Minecraft + `llama-cpp` on `<ser10>` (Split Y)**: Violates `I4` (890M prefill steals from the 54 W SMU budget and decode saturates 89.6 GB/s DDR5-5600 while MC runs) and adds MC's 9.5 GiB to the ~42 GiB estimate above, which passes the 51 GiB target. Co-hosting is retained only as a fallback if empirical Phase 3 measurements show `yifuwuqi`'s 6900HX cannot hold \<40 ms p95 MSPT after builds, LLM, and `workd` leave.
- **QLC mitigation on `yifuwuqi`**: Moving an estimated ~250 GiB of `/nix` cache, `/home`, and LLM caches off `yifuwuqi` should drop Crucial P3 Plus fill from 93% to ~60% and restore pSLC headroom (measure with `du` before Phase 4). If live Minecraft MSPT/I/O tests still show torrent-write interference, install a dedicated 500 GB–1 TB TLC NVMe in `yifuwuqi`'s empty second M.2 slot for Minecraft world data.

### 2. Local AI models, throughput targets, and `reasoning_effort` on `<ser10>`

- **STEM / coding / agents (`tools = true`, `reasoning = true`)**: `qwen4-35b-a3b` (`OS-Software/Qwen4-35B-A3B-Uncensored-Heretic-v3-GGUF`, `UD-IQ4_XS` 20.5 GB body + 11.5 GB CPU-mmap n-gram table as baseline, `UD-Q4_K_XL` 24.7 GB body as quality trial; `--load-mode mmap --lazy-mode on -ot per_layer_token_embd=CPU --spec-type draft-mtp --spec-draft-n-max 2`, test `-ub 2048`).
- **SillyTavern RP (`tools = false`, `reasoning = false`)**: `gemma-4-26b-a4b` uncensored MoE (`llmfan46/G4-MeroMero-26B-A4B-it-uncensored-heretic-GGUF` or `llmfan46/gemma-4-26B-A4B-it-ultra-uncensored-heretic-GGUF` `Q4_K_M`, 16.8 GB, `--reasoning off --reasoning-budget 0`).
- **Derived performance targets vs `yifuwuqi`** (unmeasured on SER10 MAX; ±25–35% uncertainty until `llama-bench` runs live on NixOS `chaotic.mesa-git` RADV `gfx1150`):
  - `yifuwuqi` baseline (observed/derived): `qwen3.5-9b Q6_K` ~8.5 tok/s decode / ~85 tok/s prefill; `starry-ocean-12b i1-Q6_K` ~6.0–6.5 tok/s decode / ~73 tok/s prefill.
  - `<ser10>` target (derived from Radeon 890M/780M DDR5-5600 Vulkan measurements): `qwen4-35b-a3b UD-IQ4_XS` **~16–22 tok/s** no-MTP / **~20–29 tok/s** w/ MTP `n=2`, **~210–350 tok/s** prefill; `gemma-4-26b-a4b Q4_K_M` **~23–25 tok/s** decode / **~210–300 tok/s** prefill.
- **Linux GTT sizing**: Default `amdgpu` GTT caps at 50% RAM (~30 GiB). `UD-IQ4_XS` (19.1 GiB body) runs at 98304 context on `yitaishi`'s 24 GiB card, so KV + buffers take at most ~4.9 GiB if it is fully offloaded there; `UD-Q4_K_XL` (23.0 GiB body) should then need \<=28 GiB with the n-gram table on CPU. Start with the default and raise `amdgpu.gttsize` + `ttm.pages_limit` only if `llama-bench` fails to allocate.
- **`reasoning_effort` policy**:
  - `<ser10>` `qwen4-35b-a3b`: **`high`** for interactive `build`/`plan` and DSH provider default (keeps `dsh/patch.nix`'s provider-default assertion intact); **`low`** for bounded subagents (`explore`/`light`) and headless `auto-maintenance`; **`off`** for titles/summaries.
  - `<ser10>` `gemma-4-26b-a4b` RP: **`off`**.
  - Reserve **`xhigh`** for `yitaishi` (111+ tok/s) when awake.

### 3. Minimal codebase refactor strategy (define data once)

- **Multi-host mTLS & ingress**: Parameterize `yi.mtls` (`upstreamTlsFor peer`, accepting `yirukou-client` on any `local`-ingress host), generalize `proxy-vhosts.nix` `mkRemoteVhosts` to emit vhosts for every registry host carrying `services.ingress` + `proxy`-annotated services, read Authelia's owning host once from `modules/addresses.nix`, and update `nginx/contract.nix` (`ingressAllowlist`, `authGate`) to validate every `local`-ingress host.
- **Host-parametric service & monitoring modules**: Replace hardcoded `allAddresses.hosts.yifuwuqi` in host-local modules (`postgresql.nix`, `forgejo.nix`, `forgejo-runner.nix`, `hydra/coordinator.nix`, `authelia.nix`, `webdav.nix`, `sillytavern/default.nix`) with `addresses` (asserting `addresses.services ? <svc>`), guard `sillytavern`'s `llama-cpp.service` ordering on `config.services.llama-cpp-node.enable`, derive cross-host owners (`ciHost`, `orchestratorHost`, `nfsHost`, `authHost`, `centralHost`) once in `modules/addresses.nix` for `hydra/builder.nix`, `hydra/cache-client.nix`, `nfs/client.nix`, `users/home/mcp.nix`, `users/programs/opencode.nix`, `modules/services/ai/models.nix`, `modules/services/ai/dsh/patch.nix`, `modules/desktop/web-apps.nix`, and `nix/checks/eval/ai.nix`, and generalize `monitoring/prometheus.nix` + `monitoring/exporters.nix` + `proxy-vhosts.nix` so `postgres`, `hydra-queue-runner`, `hydra-notify`, and `nix-cache` metrics are scraped over `<ser10>`'s mTLS ingress once CI moves.
- **One model on two hosts**: `modules/services/ai/models.nix` gives each model a single `targetHost`, so retargeting `qwen4-35b-a3b` would remove it from `yitaishi`. Replace `targetHost` with a per-host attrset that can override `reasoningEffort` and `quant`, add `<ser10>` to `llamaProviders`, and derive the `local` ID and loopback address from `orchestratorHost` instead of the literal `"yifuwuqi"`. Update the pinned routes in `nix/checks/apps/default.nix` and `nix/checks/unit/default.nix`.
- **Hydra without a local builder**: `modules/services/ci/hydra/coordinator.nix` always enables `hydra-builder`, ignores `remoteBuilder`, and admits only `yitaishi` on the gRPC port; `nix/checks/eval/hydra.nix` pins all of that. Add an option to drop the local builder and derive the allowed builders from the registry, then update the contract.
- **Homepage and container metrics**: `modules/services/observe/homepage/default.nix` builds tiles and the search widget from its own host's `addrs.services`, so moving SearXNG breaks evaluation and other moved services lose their tiles. Build it from every host that owns a service. `monitoring/workload-metrics.nix` (cAdvisor) and the `fail2ban` exporter in `modules/addresses/monitoring.nix` run on the central host only; extend them before Firecrawl's containers move.
- **Shared OOM policy**: Keep `hosts/yifuwuqi/oom.nix` host-local until `<ser10>` is added (two concrete callers), then extract a tiny shared oomd baseline module with per-host service caps.
- **Equivalence gate before refactor**: Capture green rendered nginx/mTLS/AI artifacts before refactoring, verify an intentionally omitted vhost/host fails contracts, restore, and re-verify green.

### 4. Acceptance gates by verification level

- **Eval & unit checks**: `nix flake check --no-build`, `.#checks.x86_64-linux.contracts` (`proxy-allowlist`, `ingress-allowlist`, `auth-gate`, `edge-proxy-headers`, `vhost-naming`, `ai-orchestrator-placement`, `hardening-baseline`), `.#checks.x86_64-linux.nix-unit-tests`, `.#checks.x86_64-linux.ast-grep`, and `.#checks.x86_64-linux.treefmt`.
- **Integration & rendered artifacts**: `.#checks.x86_64-linux.llama-cpp-presets`, `.#checks.x86_64-linux.dsh-patch-compose`, `.#checks.x86_64-linux.hydra-ci`, `.#checks.x86_64-linux.hydra-cache`, `.#checks.x86_64-linux.hydra-cd`, and `nix-diff` on `yirukou`, `yifuwuqi`, and `<ser10>` toplevel closures (Phase 2 refactor must produce zero behavioral diff for unchanged services on `yirukou` and `yifuwuqi`).
- **VM / sandbox & docs checks**: `docs`, `docs-links`, `docs-registry-sync`, `service-confinement`, `nginx-confinement`, `dr-recovery`.
- **Live observation**: AQC113 boost-ramp stress test (≥30 min clean), `llama-bench` Vulkan (`pp`/`tg` + MTP acceptance + GTT allocation), 2 h combined load test on `<ser10>`, and 2 h Minecraft play/DH test on `yifuwuqi` (\<40 ms p95 MSPT, zero OOM kills, zero NIC/GPU resets). Compare before and after with these queries against `yifuwuqi`'s Prometheus (`127.0.0.1:24090`): hours per day under 1 GiB available, minutes over 10% CPU stall, peak NVMe write latency, and peak memory per process group.

```promql
count_over_time((min_over_time(node_memory_MemAvailable_bytes{host="yifuwuqi"}[1h]) < 1073741824)[1d:1h])
count_over_time((rate(node_pressure_cpu_waiting_seconds_total{host="yifuwuqi"}[1m]) > 0.10)[30d:1m])
max_over_time((rate(node_disk_write_time_seconds_total{host="yifuwuqi",device="nvme0n1"}[1m]) / clamp_min(rate(node_disk_writes_completed_total{host="yifuwuqi",device="nvme0n1"}[1m]), 1))[30d:1m])
max_over_time((sum by (groupname) (namedprocess_namegroup_memory_bytes{host="yifuwuqi",memtype=~"resident|swapped"}))[12d:5m])
```

## Phases

### Phase 0 — Pre-arrival preparation & free fixes on `yifuwuqi`

- [ ] `(User)` Confirm `<ser10>` hostname, static LAN IPv4/ULA (`10.42.0.x` / `fd75:c55f:6d19:1::x`), and Tailscale IP (`100.69.0.x`).
- [ ] `(User)` Fix physical 100 Mb/s link negotiation on `yifuwuqi` (`eno1` and `enp4s0`).
- [x] `(AI)` Patch `zstd -T0` → `-T2` in `../mc-aset-loveland/scripts/backup.sh`.
- [ ] `(User)` Commit that patch in `../mc-aset-loveland`, run one backup, and record its peak memory and duration (previous peak: 11.9 GiB, 7.7 threads).
- [ ] `(User)` Complete Phase 2 runtime test in `../mc-aset-loveland/docs/src/plans/nix-migration-plan.md` and capture baseline Minecraft MSPT/TPS.

### Phase 1 — Hardware delivery acceptance & NixOS bootstrap (`<ser10>`)

- [ ] `(User)` Inspect delivered hardware within the Amazon return window: verify `HX 470`, 2×32 GB DDR5-5600 dual-channel (`dmidecode`), 1 TB NVMe model (`lsblk`/`nvme id-ctrl`, confirm TLC vs QLC), AQC113 PCI ID & firmware, BIOS version, NF-e/warranty terms, and power adapter. Enable BIOS Auto Power On and WOL.
- [ ] `(User)` Boot a NixOS live ISO before wiping Windows (confirm AQC113 enumerates without needing a Windows warm init; disable Windows Fast Startup if booting Windows first).
- [ ] `(User)` Run the AQC113 boost-ramp reproducer (`oloflarsson/beelink-ser10max-aqc113-hang`) uncapped and with `powerManagement.cpufreq.max = 4500000;` (verify ≥30 min clean with zero `atlantic: Boot code hanged` drops and confirm whether a newer BIOS fixes it).
- [ ] `(User)` Partition via `bootstrap-disk`, mint host keys (`nix run .#secrets -- <ser10>`), seed `/persist/keys/mtls/` leaves signed by the offline internal CA, and rekey `secrets/secrets.yaml` (`sops updatekeys -y`, per `docs/src/hardware/bootstrap-runbook.md`).
- [ ] `(AI)` Create `hosts/<ser10>/` (`configuration.nix`, `hardware.nix`, `boot.nix`, `networking.nix`, `services.nix`, `storage.nix`, `oom.nix`) with `chaotic.mesa-git` and `powerManagement.cpufreq.max = 4500000;` (if required by Phase 1 test); give `oom.nix` explicit caps for the `workd` user slice, `nix-daemon`, `hydra-evaluator` and the runner, and an oomd preference that kills builds before `llama-cpp` and PostgreSQL; register `<ser10>` in `nix/hosts.nix`, `nix/deploy.nix`, `secrets/keys.nix`, `modules/addresses/hosts.nix`, and `modules/addresses/monitoring.nix` (`scrapeHosts`, `logHosts`, `probePeers`).
- [ ] `(User)` Run `nixos-install --flake .#<ser10> --root /mnt`, enroll Tailscale (`tailscale-up`), and verify Prometheus scrapes + Vector→Loki logs on `yifuwuqi` Grafana.

### Phase 2 — Multi-host ingress, mTLS, and role-registry refactor (no service moves yet)

- [ ] `(AI)` Capture green baseline renders of `yirukou` and `yifuwuqi` nginx/mTLS/AI configs; run one negative-control omission check on `contracts` and restore.
- [ ] `(AI)` Apply every refactor in Decisions §3 to the modules it names, with no service moved and no model retargeted yet.
- [ ] `(AI)` Verify `nix flake check`, `.#checks.x86_64-linux.contracts`, `service-confinement`, `nginx-confinement`, `docs-registry-sync`, and `nix-diff` equivalence on `yirukou`/`yifuwuqi`.
- [ ] `(User)` Deploy refactored `yirukou`, `yifuwuqi`, and `<ser10>` and confirm zero regressions on every vhost, Authelia gate, and scrape target.

### Phase 3 — Migrate 24/7 `llama-cpp`, `workd`, and `hydra-builder` to `<ser10>`

- [ ] `(AI)` In `modules/services/ai/models.nix`, add `<ser10>` as a second host of `qwen4-35b-a3b` (`UD-IQ4_XS` + trial `UD-Q4_K_XL`, `high`; `yitaishi` keeps `xhigh`) and add `gemma-4-26b-a4b` RP (Heretic/MeroMero) on `<ser10>`; enable `services.llama-cpp-node` (`listenAddresses` LAN/Tailscale, `allowedClients = [ yifuwuqi ]`), `host.workd = true`, and `yi.services.hydra.builder.enable = true` (`remoteBuilder = true`, `speedFactor = 280`, `maxJobs = 12`) on `<ser10>`, and admit it on the Hydra gRPC port. On `yifuwuqi`, disable `llama-cpp-node` and the local `hydra-builder`, and set `remoteBuilder = false`. Temporarily update `sillytavern`, `opencode`, `dsh/patch.nix` (`localOnly` route), and `forgejo-runner` `sandbox-egress` (`noneUid` allow rule for `<ser10>:11436`) until Phase 4 co-locates them back on loopback.
- [ ] `(AI)` Verify `llama-cpp-presets`, `dsh-patch-compose`, `contracts`, and eval of all hosts.
- [ ] `(User)` Deploy `<ser10>`, `yifuwuqi`, and `yitaishi`; lower `yifuwuqi` BIOS VRAM carve-out (4 GiB → 512 MiB, confirming ~22.8 GiB visible RAM); run `llama-bench` on `<ser10>` (`UD-IQ4_XS` vs `UD-Q4_K_XL`, with/without `-ub 2048` and MTP `n=2`) and live 2 h Minecraft play test on `yifuwuqi` (verify \<40 ms p95 MSPT, NVMe write latency, and whether a dedicated TLC M.2 is needed on `yifuwuqi`). `hydra-evaluator` (up to 12G) stays on `yifuwuqi` until Phase 5, so run the test once with it stopped and once during an evaluation, and include one Jellyfin transcode.

### Phase 4 — Migrate AI orchestrators, search, and files to `<ser10>`

- [ ] `(User)` Sync `/home/yi/the.files` and `/srv/shares/share` (87 GiB) and `/var/lib/SillyTavern` state to `<ser10>` with ownership/permissions preserved. Keep `~/the.files/mc-aset-loveland` and the rootless Podman volumes on `yifuwuqi`: its `compose.yaml` bind-mounts `.packs`, `.backups` (including the restic repo) and the server configuration from that checkout.
- [ ] `(AI)` Move `opencode`, `dsh`, `sillytavern`, `searxng` + `tor` + local `valkey` (`db1`), `firecrawl`, `nfs-server`, `webdav`, `docs` + watcher, and their `disk-usage.paths` (`/home`, `/srv/shares/share`) to `<ser10>`; flip `orchestratorHost` / `nfsHost` in `modules/addresses.nix` so `yirukou` edge vhosts, `yitaishi`/`yixiaoqing` NFS clients, `mcp.nix`, `ai-orchestrator-placement`, and `llama-cpp` loopback paths all follow declaratively.
- [ ] `(AI)` Run full `nix flake check` and contracts; verify `yifuwuqi` drops all agent packages/secrets per `ai-orchestrator-placement`.
- [ ] `(User)` Deploy `yirukou`, `yifuwuqi`, `<ser10>`, and clients; verify `opencode.aset.love`, `dsh.aset.love`, `sillytavern.aset.love`, `searxng.aset.love`, `webdav.aset.love`, `docs.aset.love`, `firecrawl` MCP, and Tailscale NFS mounts; then remove migrated caches/dirs on `yifuwuqi`, **except `~/the.files/mc-aset-loveland` and Podman storage**.

### Phase 5 — Migrate CI, Forgejo, Hydra, and Harmonia to `<ser10>`

- [ ] `(User)` Quiesce Forgejo/Hydra on `yifuwuqi`, dump `forgejo` and `hydra` PostgreSQL databases, and transfer dumps + Forgejo state/repos + `/var/lib/hydra` + `/var/lib/nix-cache` to `<ser10>`.
- [ ] `(AI)` Enable local `postgresql` (`{ forgejo, hydra }`), `forgejo`, `forgejo-runner`, `hydra`, `harmonia`, their `disk-usage.paths`, and their mTLS scrape paths (`postgres`, `hydra-queue-runner`, `hydra-notify`, `nix-cache`) on `<ser10>`; remove them from `yifuwuqi` (`postgresql` retains `{ authelia, grafana }`) and lower its `nix-daemon` `MemoryMax` from 8G to 5G with a `MemorySwapMax`; flip `ciHost` in `modules/addresses.nix` so `hydra/builder.nix` (`yitaishi`), `hydra/cache-client.nix` (all hosts), `yirukou` vhosts, and `forgejo-runner` loopback URLs follow declaratively.
- [ ] `(AI)` Verify `nix flake check`, `hydra-ci`, `hydra-cache`, `hydra-cd`, `contracts`, and `docs-registry-sync`.
- [ ] `(User)` Restore PG dumps on `<ser10>`, deploy `yirukou`, `yifuwuqi`, `<ser10>`, and `yitaishi`; trigger a Forgejo→Hydra CI run and Harmonia cache fetch; run `nix-collect-garbage` on `yifuwuqi` and verify root fill drops to ~60% and peak RAM stays \<16 GiB with Minecraft active.

### Phase 6 — Documentation and plan retirement

- [ ] `(AI)` Add `docs/src/hosts/<ser10>.md`, update `docs/src/hosts/yifuwuqi.md`, `docs/src/services/ai-rocm.md`, `docs/src/services/hosted-services.md`, `docs/src/README.md`, and `docs/src/SUMMARY.md`, and refresh `docs/src/generated/` (`nix build .#docs-generated`).
- [ ] `(User)` Verify all live metrics after 7 days of 24/7 operation (zero OOM kills, zero AQC113 drops, p95 MSPT \<40 ms), then retire this plan.

## Rollout order

1. Phase 0 free fixes (`yifuwuqi` 100 Mb/s link, one measured `zstd -T2` backup) before hardware arrives.
1. Phase 1 hardware verification, AQC113 soak test, and NixOS bootstrap on `<ser10>`.
1. Phase 2 zero-downtime multi-host ingress/mTLS/registry refactor.
1. Phase 3 (`llama-cpp` + `workd` + `hydra-builder`) — takes LLM, dev and build load off `yifuwuqi` (the evaluator stays until Phase 5) and yields live MSPT + `llama-bench` measurements.
1. Phase 4 (AI orchestrators + search + files) — restores loopback AI/workspace locality on `<ser10>`.
1. Phase 5 (Forgejo + Hydra + Harmonia + local CI PG) — removes the evaluator (`MemoryMax` 12G) and `/nix` cache churn from `yifuwuqi`.
1. Phase 6 docs update and plan deletion upon full verification.

## Open questions

- **Hostname & addresses**: Exact hostname (`yi...`), static LAN IPv4/ULA, and Tailscale IP for `<ser10>`.
- **Phase 5 scope**: Confirm moving Forgejo/Hydra/Harmonia + a second socket-only PostgreSQL instance to `<ser10>` (Split X; no evaluator next to Minecraft, but the ~67 GiB worst case on `<ser10>`) vs keeping Forgejo/Hydra coordinator on `yifuwuqi` and accepting an eval/MC RAM overlap risk.
- **Dedicated TLC M.2 on `yifuwuqi`**: Defer buying a 500 GB–1 TB TLC NVMe for `yifuwuqi`'s empty second M.2 slot until Phase 3 live MSPT + NVMe write-latency data is measured at ~60–70% root fill.
- **Qwen4 quant on `<ser10>`**: `UD-IQ4_XS` (faster decode, ~20–29 tok/s w/ MTP) vs `UD-Q4_K_XL` (lower KLD, ~18–25 tok/s w/ MTP) — decide from Phase 3 `llama-bench` runs.
- **RP MoE choice**: `llmfan46/G4-MeroMero-26B-A4B-it-uncensored-heretic-GGUF` vs `llmfan46/gemma-4-26B-A4B-it-ultra-uncensored-heretic-GGUF` (`Q4_K_M` vs `Q5_K_M`).
