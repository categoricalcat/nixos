# Evaluate a Caddy migration

Status: Deferred. No proxy change or cutover authorized by this plan.

## Objective

Test whether Caddy can replace the nginx browser edge with less configuration to maintain, without weakening access control or breaking clients. Consider replacing the internal ingress only if the edge experiment demonstrates a clear benefit.

## Current state

`yirukou` serves browser TLS and Authelia, and both hosts serve machine endpoints over mTLS. The app ingress on `yifuwuqi` routes by HTTP `Host`, independently of the TLS peer name, and requires the gateway's client certificate subject and LAN address. See [DNS and proxy](../services/dns-and-proxy.md).

## Decisions

- Start with a disposable Caddy edge and keep both real nginx instances in place. Keep NixOS ACME and its certificate consumers. The [NixOS Caddy integration](https://search.nixos.org/options?show=services.caddy.virtualHosts.%3Cname%3E.useACMEHost) can reference existing certs; verify access and reload behavior for both Caddy and AdGuard before any cutover.
- Use Authelia's [Caddy integration](https://www.authelia.com/integration/proxies/caddy/) and `/api/authz/forward-auth`. The browser still needs a login redirect, but Caddy does not need nginx's `401`-to-`302` rewrite: it passes through [Authelia's status and redirect](https://www.authelia.com/integration/proxies/introduction/#response-statuses). Verify browser return URLs, non-GET and XHR status differences, auth outages, and that application authorization headers stay with the backend.
- Keep peer verification and route selection separate. [Caddy 2.11 sets HTTPS upstream `Host` to the upstream address by default](https://caddyserver.com/docs/caddyfile/directives/reverse_proxy#https). Set app and auth `Host` deliberately while verifying the ingress certificate as `yifuwuqi.lan`.
- Do not assume a literal nginx-to-Caddy ingress translation works. [Caddy enables strict SNI/Host matching by default with client authentication](https://caddyserver.com/docs/caddyfile/options#strict-sni-host). Keep it enabled. A full migration must demonstrate matching SNI and Host and route using per-app names or another authenticated routing key. Keep the CA check and app peer subject policy; a [leaf pin](https://caddyserver.com/docs/caddyfile/directives/tls#verifiers) changes certificate rotation semantics.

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

- [ ] (AI) Run `caddy adapt --config Caddyfile --adapter caddyfile --pretty` and `caddy validate --config Caddyfile --adapter caddyfile` with the locked package. Verify redirect and auth failure behavior, client IP and identity forwarding, upstream Host and SNI, and that exempt routes still enforce LAN access. Add coverage for static and WebSocket GoAccess paths, upload/body limits, timeouts, streaming, legacy redirects, and unknown-host handling before recommending migration.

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
