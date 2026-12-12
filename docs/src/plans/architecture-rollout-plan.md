# Architecture Security Rollout

## Status: ACTIVE — remaining lane: conditional edge

## Objective

Order the infrastructure-security work without turning independent workstreams
into false prerequisites. This document is the canonical cross-plan roadmap;
the linked plans retain ownership of their implementation details and
acceptance checks.

## Current State

### Repository-Verified

- Impermanence on `yirukou` (`hosts/yirukou/storage/default.nix`, [yirukou](../hosts/yirukou.md)) is deployed and verified 2026-12-09: `/` tmpfs `2 GiB`, `/persist` Ext4, initrd binds (`/nix`, `/var/log`, `/var/lib/nixos`), stage-2 persistence including `/var/lib/logrotate`, `unownedSweepRoot = "/persist"`, `yirukou-storage` VM test green, legacy Ext4 generations GC'd and `/persist/persist` removed.
- The apex `aset.love` vhost is the selected public-edge canary. It already
  serves its static response over HTTPS with the ACME certificate, but is not
  yet Cloudflare-authenticated or reachable from the WAN.

### External or Operational Verification Pending

- Cloudflare DNS and Authenticated Origin Pull state before the conditional
  edge tier.
- The first public hostname and its rollout date.

## Decisions

1. This roadmap owns only cross-plan sequence and gates. Each linked plan owns
   its Nix changes, deployment commands, and service-specific verification.
1. Plans distinguish repository-verified facts, dated host observations, and
   external decisions. A dated observation must not be presented as a
   permanent deployment guarantee.
1. Impermanence is a dedicated `yirukou` boot migration. It may be scheduled
   after its own revalidation and before a later `yirukou` feature release,
   but it must not share a generation with another lane's changes.
1. `yirukou` is the future public edge. Its WAN TCP ingress remains closed
   today; `aset.love` is the first public Cloudflare-to-`yirukou` canary and
   returns only `hello world`. Internal mTLS has a separate critical path and
   must not wait for that edge tier.
1. Internal administration occurs through SSH on `yifuwuqi`: no remote
   PostgreSQL, direct AdGuard administration, or anonymous Grafana Security
   dashboard. This boundary does not apply to explicitly client-facing hosted
   websites.
1. Client-facing hosted vhosts allow trusted LAN
   `10.42.0.0/24` and `fd75:c55f:6d19:1::/64`, but deny the untrusted VLAN
   `10.42.42.0/24` and `fd75:c55f:6d19:2::/64`. The same distinction must
   survive the future public-edge rollout.

## Phases

### Dedicated Maintenance Lane — Impermanence

Revalidate the disk layout, DynamicUser state, cache size, and key staging on
`yirukou`; then deploy the impermanence plan in a separate boot generation.
This lane is not a prerequisite for the current persistent-root deployments,
but becomes relevant before any later tmpfs-root release.

### Conditional Edge Lane — Cloudflare Origin Pulls

Deploy Cloudflare Authenticated Origin Pulls with the `aset.love` public
Cloudflare-proxied canary. Keep trusted-LAN browser access separate from the
Cloudflare-authenticated public listener or prove an equivalent policy; never
require a Cloudflare client certificate from LAN browsers. Validate dashboard
state, trusted-LAN access, untrusted-VLAN rejection, and direct-origin
rejection in that same release.

## Rollout Order

```mermaid
flowchart TD
    impermanence["Impermanence: isolated yirukou release"]
    publicOrigin["Public Cloudflare origin"]
    mtlsEdge["Origin Pulls: aset.love canary"]

    publicOrigin --> mtlsEdge
```

## Rollout Checklist

Check deployment items after activation; check acceptance items after their
runtime gates pass.

- [x] From a LAN client other than `yifuwuqi`, confirm that
  `curl http://10.42.0.1:9100/metrics` fails (the Service Security Phase 1
  negative probe). Verified 2026-12-12: `curl --max-time 5 -v http://10.42.0.1:9100/metrics`
  from `yitaishi` (`100.69.0.4` via `tailscale0`, which mirrors `br0`'s
  `lanTcpPorts` policy) timed out (`curl: (28)`); `ai-ssh yirukou cat /proc/net/tcp`
  confirms `:9100` (`0x238C`) binds `127.0.0.1` (`0100007F:238C`) only.
- [x] At a separate safe point, schedule and complete the impermanence
  maintenance release on `yirukou` (completed 2026-12-09; live layout in
  [yirukou](../hosts/yirukou.md) and `hosts/yirukou/storage/default.nix`).
- [ ] Deploy `aset.love` as the public Cloudflare canary with Authenticated
  Origin Pulls: pin Cloudflare's Origin Pull CA, add `ssl_client_certificate`
  and `ssl_verify_client on` through `extraConfig` on the public listener, and
  keep the trusted-LAN browser path separate so LAN browsers are never asked
  for a Cloudflare client certificate.

## Open Questions

No cross-plan design choice is open. Activate the conditional edge tier when
the `aset.love` canary is scheduled for deployment.
