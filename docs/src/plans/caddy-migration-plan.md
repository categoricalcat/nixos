# Evaluate a Caddy migration

Status: Deferred. No proxy change or cutover authorized by this plan.

## Objective

Test whether Caddy can replace the nginx browser edge with less configuration to maintain, without weakening access control or breaking clients. Consider replacing the internal ingress only if the edge experiment demonstrates a clear benefit.

## Current state

`yirukou` serves browser TLS, forwards Authelia requests, and terminates DoH on 443 and 3443. Both hosts serve machine endpoints over mTLS on 24120. The app ingress on `yifuwuqi` routes by HTTP `Host`, independently of the TLS peer name, and requires the gateway's client certificate subject and LAN address. See [DNS and proxy](../services/dns-and-proxy.md).

Research (2026-12-03) mapped every nginx mechanism to Caddy 2.11.9 against primary docs, the actual nixpkgs binary and loopback probes; see the [research handoff](caddy-research-handoff.md) for the confirmed/corrected per-host mappings. No prototype or live change yet.

## Decisions

- Start with a disposable Caddy edge and keep both real nginx instances in place. Keep NixOS ACME and its certificate consumers. The [NixOS Caddy integration](https://search.nixos.org/options?show=services.caddy.virtualHosts.%3Cname%3E.useACMEHost) can reference existing certs; verify certificate chain delivery, file access, and renewal reloads for Caddy and the remaining Nginx and AdGuard consumers. Verify Caddy can own 80/443/3443 while leaving the Nginx machine listener on 24120 untouched.
- Use Authelia's [Caddy integration](https://www.authelia.com/integration/proxies/caddy/) and `/api/authz/forward-auth`. The browser still needs a login redirect, but Caddy does not need nginx's `401`-to-`302` rewrite: it passes through [Authelia's status and redirect](https://www.authelia.com/integration/proxies/introduction/#response-statuses). Verify browser return URLs, non-GET and XHR status differences, auth outages, and that application authorization headers stay with the backend.
- Keep peer verification and route selection separate. [Caddy 2.11 sets HTTPS upstream `Host` to the upstream address by default](https://caddyserver.com/docs/caddyfile/directives/reverse_proxy#https). Set app and auth `Host` deliberately while verifying the ingress certificate as `yifuwuqi.lan`.
- Do not assume a literal nginx-to-Caddy ingress translation works. [Caddy enables strict SNI/Host matching by default with client authentication](https://caddyserver.com/docs/caddyfile/options#strict-sni-host). Keep it enabled. A full migration must demonstrate matching SNI and Host and route using per-app names or another authenticated routing key. Keep the CA check and app peer subject policy; a [leaf pin](https://caddyserver.com/docs/caddyfile/directives/tls#verifiers) changes certificate rotation semantics.
- Treat Caddy's default directive order as part of the contract. Access checks written as bare `respond` run after `forward_auth` and `handle`; keep nginx's access → auth → content sequence in a `route` block (or inside each `handle`) so a handled path cannot bypass it. `respond` takes the body before the status: `respond "text" 403`.

## Phases

### 1. Prototype the edge

- [ ] (AI) Generate an isolated Caddyfile from the same route registry and exemptions. Start with a gated Grafana route, the login portal, a native API route and DoH. Use synthetic certs and fixtures. Example below uses fixture domains, addresses and paths; it is a proposal, not tested config.

```caddyfile
(ingress_mtls) {
	transport http {
		tls_server_name yifuwuqi.lan
		tls_trust_pool file /fixture/ca.pem
		tls_client_auth /fixture/gateway.pem /fixture/gateway.key
	}
}

(lan_only) {
	@outside not remote_ip 192.0.2.0/24 2001:db8:1::/64
	respond @outside 403
}

grafana.example.test {
	tls /fixture/edge.pem /fixture/edge.key
	route {
		import lan_only
		forward_auth https://192.0.2.2:24120 {
			uri /api/authz/forward-auth
			header_up Host authelia.example.test
			header_up -Authorization
			copy_headers Remote-User
			import ingress_mtls
		}
		reverse_proxy https://192.0.2.2:24120 {
			header_up Host {hostport}
			header_up X-Real-IP {remote_host}
			import ingress_mtls
		}
	}
}

authelia.example.test {
	tls /fixture/edge.pem /fixture/edge.key
	route {
		import lan_only
		reverse_proxy https://192.0.2.2:24120 {
			header_up Host authelia.example.test
			header_up X-Real-IP {remote_host}
			import ingress_mtls
		}
	}
}
```

- [ ] (AI) Run `caddy adapt --config Caddyfile --adapter caddyfile --pretty` and `caddy validate --config Caddyfile --adapter caddyfile` with the locked package. Compare redirect and auth failure behavior, client IP, upstream Host and SNI, and auth identity forwarding. Verify a client-supplied `Remote-User` never reaches a gated backend, including when a `2xx` auth response omits it. Check that exempt routes still enforce their IP allowlists.
- [ ] (AI) Verify DoH with GET and POST DNS wire queries on both ports: 443 accepts `/dns-query` and `/dns-query/<ClientID>` from the trusted LAN; 3443 listens only on the DDR LAN socket, negotiates `h2`, accepts exact `/dns-query` from the LAN and VLAN 42, and returns `404` for other paths. Check the advertised SVCB target, port, and ALPN against the working listener.
- [ ] (AI) Check static and WebSocket GoAccess paths, upload/body limits, timeouts, streaming, and unknown-host handling. Confirm Prometheus scrapes and Vector's Loki writes still work over mTLS with the edge and machine listeners split.

### 2. Measure a complete replacement

- [ ] (AI) Compare maintained route/policy LOC and total diff against the nginx baseline, including checks, GoAccess access log format, metrics/exporter and firewall changes, ACME permissions, and OpenCode's runtime credential injection. Do not count generated Caddy JSON as maintained code.
- [ ] (AI) If the edge is simpler, test one internal Caddy listener separately. For example, use the same TLS and HTTP peer name, `yifuwuqi.lan`, and route an app request on an authenticated internal path like `/apps/grafana/…`, stripping the prefix before proxying. Keep machine paths separate; require the gateway subject and IP for app paths, and test that a machine client cannot select them. Compare with preserving app Host via per-app SNI/SANs; do not change production PKI for the experiment.

```caddyfile
https://yifuwuqi.lan:24120 {
	bind 192.0.2.2
	tls /fixture/ingress.pem /fixture/ingress.key {
		client_auth {
			mode require_and_verify
			trust_pool file /fixture/ca.pem
		}
	}
	handle_path /apps/grafana/* {
		@wrong_peer expression `{tls_client_subject} != "CN=yirukou-client" || {remote_host} != "192.0.2.1"`
		respond @wrong_peer 403
		reverse_proxy 127.0.0.1:3000 {
			header_up Host grafana.example.test
		}
	}
	handle {
		respond 404
	}
}
```

This second example sketches ingress routing only. The edge must select the internal path and send `Host: yifuwuqi.lan`; verify trusted forwarded headers and add the machine routes before comparing it with nginx.

- [ ] (AI) Draft replacement contracts and an end-to-end equivalence matrix before proposing cutover. Retain the current nginx generation as a rollback target.

## Rollout order

Prototype → compare behavior and maintained diff → decide whether to open a migration change. Any live cutover or rollback is a separate user step after those gates pass. Keep the existing deployment if Caddy only shortens the browser stanza while adding another proxy or changing internal trust.

## Open questions

- Does a complete prototype materially reduce maintained code and integration work?
- Is an authenticated path-based hop simpler than preserving app Host with separate SNI/SANs?
- Which nginx effective behaviours are intentional? Proxy timeouts are 60 s on both hosts today (the `1d`/`1h` values are dead under the recommended include); Caddy defaults to no timeout, so either preserve 60 s or restore the intent.
- Is Caddy's native `/metrics` wanted (it requires keeping the admin API on loopback), or is `admin off` preferred?
