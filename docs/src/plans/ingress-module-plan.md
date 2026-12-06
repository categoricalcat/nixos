# Consolidate ingress registration

Status: Not started. Plan only; no implementation or live changes.

## Objective

Register a proxied application by annotating its existing service record once. Generate both proxy hops from that shared data without evaluating one host from the other. Preserve the rendered nginx configuration and existing trust boundaries.

## Current state

- [The host registry](../../../modules/addresses/hosts.nix) owns service domains and backends. [The vhost generator](../../../modules/services/nginx/proxy-vhosts.nix) separately owns proxy membership and route settings for 23 applications. [The auth exemption map](../../../modules/services/nginx/auth-exemptions.nix) owns exemption reasons.
- [The edge](../../../modules/services/nginx/edge.nix) and [local ingress](../../../modules/services/nginx/local-ingress.nix) duplicate nginx enablement, server-token settings, and network ordering, but use different TLS profiles. [The disaster-recovery fixture](../../../secrets/test.nix) uses local ingress without mTLS or exporters. Prometheus and Vector also import [the mTLS module](../../../modules/services/mtls/default.nix) independently.

## Decisions

- Registration is `services.<name>.proxy` in the shared `yifuwuqi` registry. `proxy = { };` opts in with defaults; a domain without `proxy` does not expose a route. Move the current overrides and `proxy.authExempt` reasons onto those records. Filter the registry once and map directly to the two vhost maps. No mirrored NixOS registration option and no coupling to whether a backend is running.
- Add `modules/services/nginx/default.nix` with explicit `yi.ingress.role = "edge"` or `"local"`. Use static imports and role-gated `mkIf` definitions. Share only identical settings. Keep the two TLS/listener profiles and the standalone `yi.mtls` module, option paths, and import path. Keep DoH/DDR, ACME, machine endpoints, catch-alls, and other bespoke vhosts outside app registration.

## Phases

### 1. Capture the baseline

- [ ] (AI) Run the following before editing, with the same lock and unrelated working-tree inputs used for the later comparisons. Record each output path and compare the rendered files byte for byte after each refactor phase. Existing policy checks alone can miss a deleted route or a changed exemption.

  ```sh
  nix build --no-link --print-out-paths \
    '.#nixosConfigurations.yirukou.config.environment.etc."nginx/nginx.conf".source' \
    '.#nixosConfigurations.yifuwuqi.config.environment.etc."nginx/nginx.conf".source'
  ```

### 2. Unify registration

- [ ] (AI) Move membership and overrides into `services.<name>.proxy`; remove the old map and duplicate auth definitions. In [the flake contracts](../../../nix/checks.nix), keep `auth-gate` checking evaluated locations, stale exemptions, and both explicit DoH path cases. Preserve `port`, `httpPort`, and Unix sockets, upstream bind selection, auth scope, WebSockets, and proxy settings. Require identical rendered configs on both hosts.

### 3. Compose the nginx roles

- [ ] (AI) Add the shared module entry and switch [yirukou](../../../hosts/yirukou/services.nix), [yifuwuqi](../../../hosts/yifuwuqi/services.nix), and the DR fixture to explicit roles. Preserve service-defined vhost overrides and the fixture's HTTP-only path. Update [DNS and Reverse Proxy](../services/dns-and-proxy.md) and affected route references. Require identical rendered configs and unchanged nginx systemd ordering.

### 4. Verify equivalence

- [ ] (AI) Run `nix fmt -- --fail-on-change` on touched files and `nix flake check --no-build`. Build the contracts and targeted checks:

  ```sh
  nix build --no-link .#checks.x86_64-linux.{contracts,dr-recovery,pq-mtls-interop,docs,docs-links,docs-registry-sync}
  ```

  Report rendered-config equality, evaluated contracts, and sandbox/VM results separately. None establishes production behavior.

## Rollout order

Baseline → registry migration → module assembly → checks. No intermediate deploys or activation are required for these gates.

## Open questions

None for this refactor. Caddy, PKI/firewall changes, timeout fixes, and automatic route removal when an app is disabled are out of scope.
