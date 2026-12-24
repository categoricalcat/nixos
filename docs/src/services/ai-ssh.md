# AI SSH (ai-ssh) Read-Only Access

`ai-ssh` is the only sanctioned remote-access lane for AI agents. Raw `ssh`,
`scp`, `sshfs`, `mosh`, and `rsync` are denied to the opencode agent
(`users/programs/opencode.nix`); every remote read must go through
`ai-ssh <host> <command>`, which is a read-only gate **enforced on the server**.

## Usage

```bash
ai-ssh <host> <command...>
```

The wrapper (`users/scripts/ai-ssh.sh`) connects as the read-only `ai` user
using `~/.ssh/id_ai_ed25519`, encodes the command as one base64 token per
argument (no eval, spaces/quotes survive verbatim), and the server-side gate
reconstructs and dispatches it. Only the allowlisted commands below run;
anything else is rejected.

Bare hostnames resolve via the generated ssh config
(`modules/services/identity/ssh/dynamic.nix`):

- `yifuwuqi`, `yirukou` — LAN address (`10.42.0.2`, `10.42.0.1`)
- `yitaishi`, `yixiaoqing` — Tailscale address (VPN only; they expose ssh
  nowhere else)

`yichuang` is outside the registry: no gate, no key, never
identity-inventoried (uid/gid audit); inventory it by hand when it joins.

## Gate allowlist

The gate is `modules/services/identity/ssh/scripts/ai-gate.sh`, wired via
`Match User ai` in `modules/services/identity/ssh/default.nix`. It allows:

| Command                 | Allowed forms                                                                                                                                                                                                                                                                                                |
| ----------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| `hostname`              | standalone execution                                                                                                                                                                                                                                                                                         |
| `ip`                    | read-only subcommands: `route`, `addr`, `link`, `neigh`, `rule`, `mroute` with `show`/`list`                                                                                                                                                                                                                 |
| `networkctl`            | `status`, `list`, `lldp`, `label`, `dhcp-lease`                                                                                                                                                                                                                                                              |
| `ping`                  | standard ICMP ping reachability probes                                                                                                                                                                                                                                                                       |
| `systemctl`             | `status`, `is-active`, `is-failed`, `is-enabled`, `show`, `list-units`, `list-timers`, `list-sockets`                                                                                                                                                                                                        |
| `systemd-analyze`       | read-only subcommands: `time`, `blame`, `critical-chain`, `plot`, `dot`, `dump`, `unit-files`, `unit-paths`, `security`, and the other non-mutating analyzers; `--no-pager` forced; `verify`, `cat-config`, `unit-shell`, `unit-gdb`, `--root`, `--image`, `-H`/`--host`, `-M`/`--machine` denied            |
| `journalctl`            | read-only flags, `--no-pager` forced; `-f`/`--follow` (any cluster) denied                                                                                                                                                                                                                                   |
| `cat`, `ls`, `readlink` | absolute paths under `/etc`, `/proc/version`, `/proc/uptime`, `/proc/loadavg`, `/proc/meminfo`, `/proc/cmdline`, `/sys/class/drm`, `/var/log`, `/nix/var/nix/profiles`, `/nix/store`, `/run/current-system` (excluding protected secret/key paths). `/sys/class/drm` entries may resolve into `/sys/devices` |

Everything else — shell escapes, `id`, `systemctl reboot`, writes, arbitrary
binaries — is denied. Options like `-o ProxyCommand=…` as the host argument are
refused by the wrapper before ssh runs.

The `ai` user is a locked system account (`users/accounts/default.nix`): no shell, no TTY,
no forwarding, `AuthenticationMethods publickey`, `ForceCommand` the gate.
Host keys and the mesh-key/sops material under `/persist/keys` are outside the
path allowlist and additionally unreadable to the `ai` user.

## Provisioning a new host

1. On the new mesh host, run `nix run .#secrets -- <host>` from the repo root as `root` (`su -`), which
   generates `~yi/.ssh/id_ai_ed25519` and installs every minted pub into the
   committed store `secrets/keys/`.
1. Add the hostname to `keyed` in `secrets/keys.nix` and set each destination's
   `allow.ai` policy — the (string-free) machine block is hand-authored, the
   key values come from the store.
1. Rebuild the affected destinations. Only yifuwuqi's PQ (`ssh-mldsa44-ed25519`)
   AI key is authorized by the mesh.

## Threat model

- **Agent compromise** (opencode session taken over): can only run the gate's
  reads — read-only system state, journals, and allowlisted paths. Cannot
  write, escalate, or touch `/persist/keys` or user SSH material.
- **`ai` key theft**: same as agent compromise — the key is server-gated, so
  there is nothing beyond the allowlist to run.
- **Host-key pinning**: mesh host keys are pinned in `/etc/ssh/ssh_known_hosts`
  (`modules/services/identity/ssh/known-hosts.nix`), generated from `secrets/keys.nix`.
  `ssh.aset.love` (LAN and Tailnet subnet route) and the out-of-band
  Cloudflare path `cloudflare.aset.love` both verify `yifuwuqi`'s pinned key
  through `HostKeyAlias`.
