# File Sharing (NFSv4.2 & WebDAV)

The infrastructure provides shared network storage using kernel **NFSv4.2 over Tailscale** (`wg-v1-ts-pqh-v1`) for low-latency POSIX mounts and **WebDAV (`dufs`)** over HTTPS for browser and native DAV clients.

______________________________________________________________________

## 1. Storage Shares & Mount Architecture

```text
┌─────────────────────────────────────────────────────────────┐
│               yifuwuqi (100.69.0.6, NFSv4.2 + dufs)         │
│  ┌─────────────────────────┐     ┌───────────────────────┐  │
│  │ Export: /share          │     │ Export: /the.files    │  │
│  │ Path: /srv/shares/share │     │ Path: ~yi/the.files   │  │
│  │ all_squash -> yi:yi     │     │ all_squash -> yi:yi   │  │
│  └───────────▲─────────────┘     └───────────▲───────────┘  │
└──────────────┼───────────────────────────────┼──────────────┘
               │ NFSv4.2 TCP 2049 (tailscale0) │
               │ Tailscale wg-v1-ts-pqh-v1     │
┌──────────────┴───────────────────────────────┴──────────────┐
│                     NFS Client Gang                         │
│            (yitaishi, yixiaoqing, yichuang/WSL2)            │
│  ┌─────────────────────────┐     ┌───────────────────────┐  │
│  │ /mnt/nfs/share          │     │ /mnt/nfs/the.files    │  │
│  └─────────────────────────┘     └───────────────────────┘  │
│  ┌───────────────────────────────────────────────────────┐  │
│  │ nfs-mounts-recover.timer (30s auto-recovery loop)     │  │
│  └───────────────────────────────────────────────────────┘  │
└─────────────────────────────────────────────────────────────┘
```

______________________________________________________________________

## 2. NFSv4.2 Server Configuration (`modules/services/files/nfs/server.nix`)

Hosted on `yifuwuqi` using the Linux kernel NFSv4 server (`services.nfs.server`):

- **Transport & Access Control**: `nfsd` binds exclusively to `100.69.0.6` (`tailscale0`) on TCP `2049`, with UDP, NFSv3, NFSv4.0, `rpcbind` (`:111`), and `rpc-statd` disabled (`vers4.1` and `vers4.2` enabled). `yifuwuqi`'s firewall opens TCP `2049` on `tailscale0` only (never `eno1`), so all LAN and roaming traffic rides Tailscale's post-quantum WireGuard (`wg-v1-ts-pqh-v1`).
- **Configured Exports** (scoped to `100.64.0.0/10`, enforced by the `crypto-lan` contract):
  - **`/srv/shares`** (`fsid=0,crossmnt,ro,root_squash,no_subtree_check,insecure`): NFSv4 pseudo-root.
  - **`/srv/shares/share`** (`fsid=1`): General-purpose storage (`0775 yi:yi`, self-bind-mounted so `nfsd` crosses out of the `ro` pseudo-root), exported `rw,sync,no_subtree_check,all_squash,anonuid=1000,anongid=1000,insecure`.
  - **`/srv/shares/the.files`** (`fsid=2`): Bind-mount of `/home/yi/the.files` (primary dotfiles and NixOS repo root), same `all_squash` options.
- **WSL2 Compatibility**: `insecure` permits NAT'd unprivileged source ports (`>= 1024`) from WSL2 (`yichuang`) through Windows Tailscale; peer identity is enforced by Tailscale and `tailscale0` firewalling.
- **Boot Ordering**: `nfs-server.service` orders after `tailscaled.service` and waits up to 30s (`nfs-wait-tailscale-ip`) for `100.69.0.6` on `tailscale0` before starting `nfsd`. If the wait expires (after a power cut `tailscaled` only reaches Running once `yirukou` and the modem are back; observed 2026-12-15), `OnFailure=nfs-server-retry.service` (with no start limit on either unit) sleeps 30s and re-queues `nfs-server.service` until the address exists (`Restart=on-failure` on `nfs-server.service` itself is cancelled by upstream's `Requires=nfs-mountd.service` / `BindsTo=nfs-server.service` stop cascade when `ExecStartPre` fails).
- **Startup Path**: `nfs-server.service` runs `nfsdctl autostart || rpc.nfsd`. With nfs-utils 3.2.1 on kernel 7.3, `nfsdctl` exits `Invalid argument` with or without `rpcbind`, `host=`, and the version keys (A/B VM runs, 2026-12-13), so `rpc.nfsd` starts `nfsd` from the same `nfs.conf`. With the stock version set (NFSv3 enabled) and no `rpcbind`, that fallback fails (`unable to set any sockets for nfsd`), so `vers3 = false` is load-bearing; `nfs-v4-no-rpcbind` asserts the resulting `/proc/fs/nfsd/versions` and the single `100.69.0.6:2049` listener.

______________________________________________________________________

## 3. NFSv4.2 Client Automounts (`modules/services/files/nfs/client.nix`)

Deployed across client machines (`yitaishi`, `yixiaoqing`, `yichuang`):

### 3.1 Systemd Automount Units

Mount points are mounted on-demand via `x-systemd.automount`:

- `/mnt/nfs/share` -> `100.69.0.6:/share`
- `/mnt/nfs/the.files` -> `100.69.0.6:/the.files`

Mount options:

- `vers=4.2`, `proto=tcp`, `hard`, `timeo=100`, `retrans=3`, `noatime`, `nodiratime`, `x-systemd.automount`, `x-systemd.mount-timeout=10s`, `noauto`, `nofail`, `_netdev` (plus `x-systemd.after=tailscaled.service` when `services.tailscale.enable` is true).

### 3.2 Automated Mount Recovery

- **`nfs-mounts-recover.service`**: Checks automount units and resets/restarts any failed unit after roaming or server reboots.
- **`nfs-mounts-recover.timer`**: Runs every **30 seconds**.
- **Manual remount**: a mounted client keeps the file handles from its first lookup, so a server-side export change (such as the `/srv/shares/share` self-bind) reaches it only after, as root, `systemctl stop mnt-nfs-share.mount; systemctl start mnt-nfs-share.automount`. `nfs-mounts-recover` revives failed units only, so a stopped automount (for example after a second `umount -l`) stays down until started.

______________________________________________________________________

## 4. WebDAV Storage (`modules/services/files/webdav.nix`)

- **Host**: `yifuwuqi` (`127.0.0.1:24084`, proxied via PQ mTLS through `yirukou` at `https://webdav.aset.love`).
- **Engine**: `services.dufs` running as `yi:yi` (`UMask = "0002"`, symlink escape disabled).
- **Root Path**: `/srv/shares` (exposing `/share` and `/the.files`).
- **Features**: Full RFC 4918 WebDAV (`PROPFIND`, `MKCOL`, `PUT`, `COPY`, `MOVE`, `LOCK`, `UNLOCK`, `DELETE`), web file manager UI (upload, search, zip archive), unlimited streaming upload size (`client_max_body_size 0`, proxy buffering off, 1-day timeouts), HTTP Basic Auth derived from SOPS `samba/credentials/yi` (`dufs-auth.service` -> SHA-512 crypt `/run/dufs-auth/env`, `proxy.authExempt`, LAN/tailnet allowlist on `yirukou`).

______________________________________________________________________

## 5. Key Source Files

- `modules/services/files/nfs/server.nix`
- `modules/services/files/nfs/client.nix`
- `modules/services/files/webdav.nix`
- `hosts/yifuwuqi/services.nix`
