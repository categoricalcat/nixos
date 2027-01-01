# Monitoring & Observability Stack

The infrastructure runs a centralized Prometheus, Grafana, Loki, and Vector monitoring stack for real-time metrics collection, dashboard visualization, and structured journal log indexing.

______________________________________________________________________

## 1. Monitoring Topology

```text
┌─────────────────────────────────────────────────────────────┐
│                       yirukou (Edge Router)                 │
│  ┌─────────────────────────┐     ┌───────────────────────┐  │
│  │ Local Exporters         │     │ Vector Agent          │  │
│  │ (node, systemd, process,│     │ (ships journald logs) │  │
│  │  redis, nginx, adguard, │     └───────────┬───────────┘  │
│  │  unbound, smokeping,    │                               │
│  │  blackbox, smartctl)    │                               │
│  └───────────▲─────────────┘                 │              │
└──────────────┼───────────────────────────────┼──────────────┘
               │ Scrape (15s interval)         │ Ingest over LAN
┌──────────────┼───────────────────────────────┼──────────────┐
│              │                               ▼              │
│  ┌───────────┴─────────────┐     ┌───────────────────────┐  │
│  │ Prometheus Server       │     │ Loki Log Server       │  │
│  │ (30d retention, :24090) │     │ (7d retention, :24100)│  │
│  └───────────┬─────────────┘     └───────────┬───────────┘  │
│              │                               │              │
│              └───────────────┬───────────────┘              │
│                              │ Datasources                  │
│  ┌───────────────────────────▼───────────────────────────┐  │
│  │ Grafana Visualization Server (unix:/run/grafana/...)  │  │
│  │ • PostgreSQL Backend                                  │  │
│  │ • Declarative JSON / Nix Provisioned Dashboards       │  │
│  │ • Authelia Header Login (auth.proxy)                  │  │
│  └───────────────────────────────────────────────────────┘  │
│                    yifuwuqi (Core Server)                   │
└─────────────────────────────────────────────────────────────┘
```

- **Central Host (`yifuwuqi`)**: Hosts the storage engines (Prometheus, Loki, PostgreSQL), Grafana UI, and central scrapers.
- **Scrape Hosts (`yirukou`, `yifuwuqi`)**: Monitored endpoints. Every exporter binds `127.0.0.1` and is reached only through its host's mTLS ingress at `/<name>/metrics`; no exporter port is exposed to the LAN.
- **Workstation (`yitaishi`)**: Stays outside `scrapeHosts` and `logHosts` (no mTLS, smokeping, blackbox, or smartctl). Exposes `node` (`systemd` scoped to `aiUnits.yitaishi` + `drm`) on `100.69.0.4:9100` via a source-scoped firewall rule admitting only `yifuwuqi` (scraped as `node-workstation` every `30s`, `5s` timeout) and serves llama.cpp `/metrics` per base model (`autoload=false`) over Tailscale.
- **Log Shipping**: Vector agents on `logHosts` stream the full systemd journal to Loki through the `yifuwuqi` mTLS ingress at `/loki/`. On `yitaishi`, Vector ships only `aiUnits.yitaishi` to `http://100.69.0.6:24101`, where a `FreeBind` socket (`loki-tailnet-proxy.socket`, firewall-scoped to `yitaishi`) forwards via `systemd-socket-proxyd` to a loopback nginx vhost (`127.0.0.1:24102`) that proxies only `POST /loki/api/v1/push` and returns `404` otherwise.

______________________________________________________________________

## 2. Exporter Gang & Metadata Specification

Exporters are declaratively registered in `modules/addresses/monitoring.nix` (exported as `allAddresses.monitoring.exporters`) and dynamically instantiated on hosts via `modules/services/observe/monitoring/exporters.nix`:

The matrix below is generated from `modules/addresses.nix` and the evaluated
exporter config (`docs/src/generated/monitoring.md`; the `docs-registry-sync`
check blocks drift). Scrape interval is `15s` everywhere except Smartctl
(`60s`); Smokeping additionally pings the probe ladder at a `5s` interval.

{{#include ../generated/monitoring.md}}

Connection notes: Node carries the `systemd`, `drm` (amdgpu load/VRAM/GTT), and `textfile` collectors on `scrapeHosts` (`yitaishi` omits `textfile` and scopes `systemd` via `--collector.systemd.unit-include`); Nginx
scrapes `http://127.0.0.1/nginx_status`; Postgres connects over the local unix
socket `/run/postgresql` as superuser `postgres`; AdGuard scrapes the AGH API
on `:3333`; Unbound reads the control socket `/run/unbound/unbound.ctl`; Redis
reads the unix socket `/run/redis/redis.sock`.

Non-central hosts export nothing to the LAN: every exporter binds `127.0.0.1`, and Prometheus scrapes `https://<host>:24120/<exporter>/metrics` through the mTLS ingress with its client certificate. The one exception is the AdGuard exporter on `yirukou`, whose binary binds all interfaces regardless; it stays unreachable because no firewall rule admits its port, and it is still scraped over the ingress like the rest.

### Workload resource metrics

cAdvisor runs separately on `yifuwuqi` at `127.0.0.1:8080` and uses the
rootful Podman socket. Prometheus scrapes it as job `cadvisor`. The collectors
provide complementary views:

| Scope            | Prometheus job | Coverage                                                 |
| ---------------- | -------------- | -------------------------------------------------------- |
| Podman container | `cadvisor`     | CPU, working-set memory, network, filesystem I/O         |
| Executable group | `process`      | CPU, resident memory, disk I/O, process/thread counts    |
| systemd unit     | `systemd`      | State, restart count, IP ingress/egress                  |
| Host             | `node`         | Aggregate CPU, memory, filesystem, and interface traffic |

Process metrics group matching executable names across the host, including
processes inside containers. Use cAdvisor when container attribution matters.
Linux does not expose general per-PID network counters through `/proc`, so
network attribution is per container or per systemd unit.

Useful PromQL:

```promql
topk(10, sum by (host, name) (rate(container_cpu_usage_seconds_total{name!=""}[5m])))
topk(10, sum by (host, groupname) (namedprocess_namegroup_memory_bytes{memtype="resident"}))
topk(10, sum by (host, name) (rate(systemd_service_ip_ingress_bytes[5m])))
increase(systemd_service_restart_total{name="podman-firecrawl.service"}[15m])
```

For live commands and Podman storage repair, see
[Podman Operations](podman-operations.md).

### Internet Probing & Failover

Probes are generated from `probePeers` (`modules/addresses/monitoring.nix`). The peers form
a **failure-domain ladder**: each rung sits one step further out, so an outage
localises to the first rung that stops answering. `tier` carries the rung and is
numerically prefixed so Grafana, which sorts label values lexicographically,
orders the series by distance:

| Peer         | Tier         | Scope      | IPv4          | IPv6                   | Layers          | RTT    |
| ------------ | ------------ | ---------- | ------------- | ---------------------- | --------------- | ------ |
| `yirukou`    | `1-lan`      | `lan`      | `10.42.0.1`   | `fd75:c55f:6d19:1::1`  | icmp, dns       | \<1 ms |
| `yifuwuqi`   | `1-lan`      | `lan`      | `10.42.0.2`   | `fd75:c55f:6d19:1::2`  | icmp, dns       | \<1 ms |
| `redebr`     | `2-isp`      | `internet` | `45.68.81.57` | `2001:12f8:0:2::53:57` | icmp            | ~3 ms  |
| `ntpbr`      | `3-country`  | `internet` | `200.160.0.8` | `2001:12ff::8`         | icmp            | ~10 ms |
| `cloudflare` | `4-external` | `internet` | `1.1.1.1`     | `2606:4700:4700::1111` | icmp, dns, http | ~11 ms |

- `redebr` is our ISP, AS264111. The probed address is its border interface on
  the IX.br Rio exchange, published in PeeringDB. RedeBr's in-path internal
  hops answer neither echo nor TTL-exceeded, so this is the nearest ISP-owned
  address that can be probed at all.
- `ntpbr` is `a.ntp.br` (NIC.br, São Paulo), unicast rather than anycast, so the
  rung genuinely measures the path out of the state.
- `cloudflare` is the external anycast baseline and the only peer carrying all
  three layers. It tests service reachability rather than geographic distance.
- IX.br **São Paulo** route servers are deliberately absent: they answer ICMP
  only from within the exchange LAN.

A peer may omit `v6` when its origin publishes no IPv6 address; that drops the
family for that peer rather than inventing a counterpart. Every peer currently
has both.

DNS peers are the resolvers (AdGuard -> Unbound on the two LAN peers, public
resolvers otherwise); HTTPS uses one URL per peer (Cloudflare's captive-portal
endpoint) with the family pinned by the blackbox module.

Smokeping sends one ICMP request to each target every 5 seconds. Prometheus
scrapes every 15 seconds, so each scrape contains roughly three new samples and
each dashboard 5-minute percentile window contains roughly 60.

Two rules trim the fan-out:

- `monitoring.ipv6Egress` is `false`, so `internet` peers are probed over IPv4
  only. There is no IPv6 path off-net
  (see [IPv6: ULA now, GUA later](../networking/ipv6-ula-gua.md)), and probing
  it would only produce permanently failing series. The `lan` peers keep both
  families, which is where the v4-vs-v6 comparison lives. Flipping the flag to
  `true` restores the mirrored internet probes and smokeping targets for peers
  that have `v6`.
- A host never probes its own peer entry for ICMP, HTTP or smokeping: pinging
  itself measures nothing the exporters do not already cover. The `dns` and
  `dns6` layers are the one exception — the self-probe runs through the local
  stub, the resolver hop and AdGuard, so it is what keeps that chain under test
  without a second exporter. Each host therefore issues 9 blackbox probes and 5
  smokeping targets, and `probe_success{layer=~"dns6?", scope="lan"}` has four
  series whose `peer` equals their `host`.

Blackbox modules (`blackbox.yml`) are named after the layer and all set
`ip_protocol_fallback: false`, so a module never silently answers over the other
family. A single `probe` scrape job fans out over host x probe; series carry
`host` (origin, same meaning as every other job), `layer`
(`icmp`/`dns`/`http`/`icmp6`/`dns6`/`http6`), `family` (`v4`/`v6`), `peer`,
`scope` (`internet`/`lan`), `tier` (the ladder rung) and `instance` (target).
`up{job="blackbox"}`
measures exporter reachability; `probe_success` measures the target. Smokeping's
target list is built per host in `exporters.nix` from the same peer table; its
native `host` label (the ping target) is relabeled to `target`, and metric
relabeling derives the same `peer`, `family`, `scope` and `tier` labels from the
address so latency panels can plot both families together and sort by rung.

`wan-monitor` atomically writes `gateway_failover.prom` for the node-exporter
textfile collector whenever it installs or withdraws the primary default
route. It exposes `gateway_failover_primary_active`, labelled with the primary
`interface`, and `gateway_failover_last_transition_timestamp_seconds`; the node
scrape adds the source `host` label. On `yirukou`, primary means its primary
WAN; on `yifuwuqi`, it means the LAN route through `yirukou` rather than its
direct fallback.

The security monitor's unowned-file sweep starts at
`services.security-monitor.unownedSweepRoot` (default `/`): hosts with a tmpfs
root point it at their persistent disk so the sweep keeps seeing real
files instead of RAM (`/persist` on `yirukou`, declared in
`hosts/yirukou/services.nix`).

The provisioned **Internet** dashboard is split by scope, not by family: each
panel (availability, reachability, ICMP/DNS/HTTPS duration, smokeping
percentiles and loss) plots v4 and v6 of the same peers together, with exporter
state and failover state alongside.

______________________________________________________________________

## 3. Grafana & Declarative Dashboards (`modules/services/observe/monitoring/grafana.nix`)

- **Domain**: `https://grafana.aset.love` (proxied to Unix socket `/run/grafana/grafana.sock`, `0660 grafana:nginx`).
- **Database Engine**: PostgreSQL socket connection (`type = "postgres"`, database `grafana`).
- **Authentication**: No login of its own. Form login is disabled and `auth.proxy` trusts the `Remote-User` header set by the Authelia gate on `yirukou`; Unix socket permissions ensure only the mTLS-verified local ingress can connect. Users are created on first visit with the `Admin` organization role.
- **Secrets**: `services/grafana/secret-key` managed via Sops-nix.
- **Provisioned Data Sources**:
  - `Prometheus` (default, uid: `prometheus`, url: `http://127.0.0.1:24090`)
  - `Loki` (uid: `loki`, url: `http://127.0.0.1:24100`; Loki binds loopback and is otherwise reachable only through the mTLS ingress)
- **Provisioned Dashboards**:
  - **Vendored JSON Dashboards**: `adguard.json` (grafana.com 23579 rev 3) and `unbound.json` (grafana.com 21006), sanitized during Nix build with `jq` to remove stale IDs and remap datasources.
  - **Nix Declarative Dashboards**: `systemd-units.json`, `fail2ban.json`, `prometheus.json`, `loki.json`, `grafana.json`, `postgres.json`, `valkey.json`, `internet.json`, `security.json`, `containers.json`, `workloads.json`, `disk.json`, `arr-media.json`, `ai-stack.json`.

The **AI Stack** dashboard tracks `yitaishi` reachability, loaded models per host (`llama-cpp` job scraping `/metrics?model=<id>&autoload=false` for each base model in `modules/services/ai/models.nix`), prompt/generation token throughput computed from monotonic counters, active and queued loaded-model requests (excluding router model-swap waits), context peak, speculative draft acceptance, amdgpu load/VRAM/GTT (`node_drm_*`), AI unit state across both hosts (leaving offline `yitaishi` windows blank), `yifuwuqi` cgroup CPU/memory/restarts, and filtered AI service logs from Loki. `Prometheus (Self)` scopes `Target Health` to `up{job!~"llama-cpp|node-workstation"}` so offline `yitaishi` and unloaded models do not turn it red. Generated alert rules (`rules/ai.nix`, driven by `monitoring.aiUnits`) define `AiUnitFailed`, `AiServiceRestartLoop`, and `LlamaQueueBacklog`.

The **Arr & Media Stack** dashboard combines Jellyfin's loopback `/metrics` (`prometheus-net` request rate, p95 latency, in-flight requests; blocked with `404` on the `jellyfin.aset.love` vhost), native + Podman unit health/restarts/network for Jellyfin, Seerr, Pinepods, Gluetun, qBittorrent, slskd, and the \*arr stack, sync timer ages, and `/persist/media/*` disk sizes. Native service CPU and memory come from cAdvisor's `/system.slice/<unit>` cgroups, so child processes such as `ffmpeg` count towards their service.

Its log panels (error/warn counts, lines by level, errors by service, recent errors, and a browser driven by the service, level and search variables) query Loki. Each app prints its own level token, so the dashboard parses `level` at query time; lines without a token (stack traces, startup banners, all of Digarr) are `other`. API keys in URLs are masked and qBittorrent's temporary-password line is dropped on the dashboard only; both remain in Loki.

The **Disk Usage** dashboard plots filesystem fill and a sorted table of configured directory sizes (`node_disk_path_bytes`, scanned daily by `services.disk-usage` via node-exporter textfiles on `yifuwuqi` and `yirukou`). `kind=data` paths can be cleaned directly over root SSH; `kind=system` paths (`/nix`, databases, container storage) stay on the scheduled maintenance timers.

The **Workloads** dashboard shows top programs and systemd units by resource
use on every scrape host. The **Containers** dashboard shows Podman CPU,
memory, network, and block I/O on hosts that run cAdvisor (`yifuwuqi`).
**Node Exporter Full** is host CPU, memory, disk, and network. Prometheus
evaluates `WorkloadExporterDown` and `PodmanServiceRestartLoop`; without
Alertmanager, firing alerts are visible in Prometheus/Grafana but do not send
notifications.

______________________________________________________________________

## 4. Log Shipping with Vector (`modules/services/observe/monitoring/promtail.nix`)

Log shipping uses **Vector** (`services.vector`):

- **Source**: `sources.journald.type = "journald"` with full systemd journal access on `logHosts`; on `yitaishi`, `include_units` restricts collection to `allAddresses.monitoring.aiUnits.yitaishi` so desktop logs stay local.
- **Sink**: `sinks.loki.type = "loki"` pointing at `https://10.42.0.2:24120/loki` with mTLS client certs on `logHosts`, and at `http://100.69.0.6:24101` (`healthcheck.enabled = false`) on `yitaishi` through the push-only tailnet proxy (`loki-tailnet-proxy.socket` -> `127.0.0.1:24102`).
- **Labels Attached**: `host = <hostName>`, `job = "systemd-journal"`, `unit = "{{ unit }}"`. Launch tokens matching `token=...` are redacted before shipping.

______________________________________________________________________

## 5. Key Source Files

- `modules/services/observe/monitoring/prometheus.nix`
- `modules/services/observe/monitoring/grafana.nix`
- `modules/services/observe/monitoring/loki.nix`
- `modules/services/observe/monitoring/promtail.nix`
- `modules/services/observe/monitoring/exporters.nix`
- `modules/services/observe/monitoring/blackbox.yml`
- `modules/services/observe/monitoring/adguard-exporter/`
- `modules/services/observe/monitoring/dashboards/`
- `modules/services/observe/monitoring/rules/`

______________________________________________________________________

## 6. DNS Privacy & Query Log Retention

- **RAM-Only Query Log**: The AdGuard Home query log is RAM-only (`file_enabled = false`) on `yirukou`, avoiding query logging to disk while continuing to feed `adguard-exporter`.
- **Retention Knob**: Log retention is governed in-memory by `size_memory` (50,000 entries) rather than the disk rotation `interval`.
- **Client IP Granularity**: `anonymize_client_ip` stays off (`false`) to preserve client IP granularity for per-client Prometheus metrics and Grafana dashboard panels (`adguard_query_client_reason_total`).
