# Soulseek error fixes

Status: Deployed and ports verified. Only the 24-hour journal comparison remains. The window has closed. This session on yitaishi lacks `ai-ssh`.

## Objective

Remove the locally caused `slskd` failures on `yifuwuqi` using the existing `gluetun` container.

Not fixable here: peer quota rejections (`Too many megabytes`) and peers that are offline or overloaded.

## Current state

Commit `333b32c` is in `a1514ec`, which the user reports deployed on all hosts. The configuration now requests two ports, enables slskd forwarding and rotates daily at 05:00. Follow-up `45ecb3c` shortened unsuccessful download retention to 60 minutes. Compare journal events, since the retained transfer list cannot represent the full day.

### Prior configuration (2026-12-27)

- `modules/arr/vpn.nix` requests one Proton port, used by qBittorrent. `slskd` has `port_forwarding: false`.
- `modules/maintenance.nix` rotates `gluetun` at `00/6:00:00`, which restarts `slskd` and cancels active transfers.
- `soularr.service` starts without checking that `slskd` is logged in to Soulseek.
- Gluetun (running commit `db944d0`) sorts forwarded ports. Its API field `port` and `{{PORT}}` are both the lowest one. `slskd` 0.26.2 reads only `port`.

## Decisions

- `slskd` takes the first port and qBittorrent the last, so they never share one.
- Rotate daily at 05:00, an empty slot in the timetable. Trade-off: the VPN IP changes once a day instead of four times, and transfers active at 05:00 are still interrupted.
- No check that `slskd` is connected to Soulseek before a soularr run (dropped 2026-12-27 at the user's request). A run that starts during a VPN restart can still fail its searches.
- Keep soularr's timeouts and `slskd`'s retry count unchanged. Raising them would only wait longer on dead peers.

## Phases

### 1. Implementation

- [x] (AI) `modules/arr/vpn.nix`: request two ports, give qBittorrent the last one, allow `GET /v1/portforward`, silence successful `wget` calls.
- [x] (AI) `modules/arr/slskd.nix`: `port_forwarding: true`.
- [x] (AI) `modules/maintenance.nix`: `gluetunRotate` daily at 05:00.
- [x] (AI) Update the unit and eval checks and `docs/src/services/arr-stack.md`, then run the `pre-commit` skill checks.

### 2. Rollout

- [x] (User) Review, commit and deploy to `yifuwuqi`.
- [x] (AI) Verify through `ai-ssh`: gluetun logs two forwarded ports; `slskd` logs `Forwarded port: N`, different from qBittorrent's port; qBittorrent's port is still reachable. Observed 38056 (`slskd`) and 43152, both open from outside.
- [ ] (AI) After 24h, compare `TimedOut`, `Cancelled` and `Succeeded` counts with the baseline.

Use the half-open interval from 2026-12-27 19:07 to 2026-12-28 19:07 at UTC−03. Verify journal coverage before interpreting missing states as zero. From a session with the read-only wrapper, collect only aggregated outcomes.

```sh
ai-ssh yifuwuqi "journalctl -u podman-slskd --since '2026-12-27 22:07:00 UTC' --until '2026-12-28 22:06:59.999999 UTC' --no-pager -o cat | grep -oE '\[DOWNLOAD\].* => Completed, [A-Za-z]+' | grep -oE '[A-Za-z]+$' | sort | uniq -c"
```

Baseline, `[DOWNLOAD] … => Completed, <state>` lines in the `podman-slskd` journal, 2026-12-26 19:07 to 2026-12-27 19:07 -03: `Succeeded` 1184, `TimedOut` 284, `Rejected` 51, `Cancelled` 26, `Errored` 17, `Aborted` 5.

## Rollout order

1. Implementation and checks.
1. Deploy `yifuwuqi`. This restarts `gluetun` and everything behind it: qBittorrent, `slskd`, FlareSolverr, torrent-indexer and BitMagnet.
1. Live verification, then the 24h comparison.

Risks:

- If Proton refuses the second port, gluetun fails the whole port-forwarding step, so qBittorrent loses its port too. Rollback: `VPN_PORT_FORWARDING_PORTS_COUNT` back to `1` and `port_forwarding: false`; qBittorrent then works unchanged, because the last port is the only port.
- `slskd` disconnects from Soulseek whenever gluetun has no port. The port changed twice within two minutes of the 12:00 and 18:00 restarts on 2026-12-27, so brief disconnects after a rotation will remain.

## Open questions

- How did counts and shares of completed events change? The baseline has 1,567 events. Two days with different peers, traffic and rotation schedules cannot isolate the effect of forwarding.
