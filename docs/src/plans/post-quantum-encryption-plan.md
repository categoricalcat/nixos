# Post-Quantum & Post-AI Cryptographic Hardening

Status: Active — Stage 4a (AI) complete 2026-12-06: PQ key paths registered in `secrets/keys.nix`, mint tooling in the `secrets` scripts, `sshd` guards every configured host key with `generateHostKeys = false` (PQ becomes required only at 4c). Next gate: Stage 4b `(User)` — as root on `yifuwuqi`, `yirukou`, `yitaishi`, `yixiaoqing`, run `nix run .#secrets` to mint `ssh_host_mldsa44_ed25519_key` + `id_ai_mldsa44_ed25519`, then paste the printed `host sshPq` / `ai sshPq` public keys into `secrets/keys.nix`. Stage 3 recap: every keyed host decrypts with the PQ age key only, `ageSshKeyPaths: []` fleet-wide; the fleet file lives on `yifuwuqi` and `yirukou`, clients hold local minimal ciphertexts.

## Objective

Protect the fleet (`yirukou`, `yifuwuqi`, `yitaishi`, `yixiaoqing`, `yichuang`) against **quantum** threats (Harvest-Now, Decrypt-Later / HNDL and future CRQC authentication forgery) and **AI-era** threats (accelerated cryptanalysis, LLM-assisted credential cracking, ML encrypted-traffic/keystroke-timing analysis, automated downgrade exploitation, and local AI-agent key exfiltration) via a **multi-stage, zero-lockout rollout**. **OpenSSH** is the worked flagship migration, followed by overlays/tunnels/LAN transport, SOPS secrets at rest, TLS/mTLS PKI, identity/disk encryption, and continuous contract enforcement.

## Current state

### Evidence status (2026-12-04, `/fp-check` ladder)

- **Observed runtime** (`yifuwuqi`, plus read-only `ai-ssh yirukou` & network probes):
  - `ssh -G yifuwuqi` & `ssh -G cloudflare.aset.love`: `KexAlgorithms` pinned to `curve25519-sha256,curve25519-sha256@libssh.org,diffie-hellman-group-exchange-sha256`; `Ciphers` prefers `aes128-gcm@openssh.com` + CTR; `MACs` prefers `umac-64-etm@openssh.com`; `Compression no` is active everywhere (`Compression yes` on lines 42 & 51 of `users/assets/dotfiles/ssh/config` is **dead code** shadowed by line 17 `Host *`); `IdentityFile ~/.ssh/id_ed25519` emitted twice (Home Manager + dotfile).
  - `ssh-audit -n -p 24212 10.42.0.2`: `OpenSSH 10.6` advertises `mlkem768x25519-sha256` & `sntrup761x25519-sha512`, accepts classical KEX fallbacks (`curve25519-sha256`, `diffie-hellman-group-exchange-sha256` 2048-bit fallback), `aes128-gcm`, `aes*-ctr`, `zlib@openssh.com`, and `ssh-ed25519`-only host key; LAN `Match Address` enables `PasswordAuthentication yes` & `KbdInteractiveAuthentication yes`.
  - `openssl s_client`: `10.42.0.1:443` (`aset.love`), `10.42.0.1:853` (`dns.aset.love`), and `10.42.0.2:24120` (`yifuwuqi.lan`) already negotiate `TLSv1.3` + `X25519MLKEM768` (`:853` picks `TLS_AES_128_GCM_SHA256`).
  - `samba 4.25.1` `testparm`: `server min protocol = SMB2_02`, `server smb encrypt = default`; client mounts (`modules/services/samba/client.nix`) omit `seal`.
- **Input-verified** (`/etc/nix/inputs`, `nixpkgs` `c555305170f8bdcc9d420912c04cdf3d6d61d08c`, `sops-nix` `d797e27c9d03344ffafabb8552549441517b04df`):
  - `sshd.nix:47-74`: `settingsFormat` only joins lists for `Ciphers`, `KexAlgorithms`, `Macs`; `HostKeyAlgorithms` and `PubkeyAcceptedAlgorithms` must be comma-separated strings or eval throws. `services.openssh.generateHostKeys` defaults to `true`.
  - `sops-install-secrets/main.go:1434-1440`: setting `sops.age.keyFile` aborts activation fatally (`cannot read keyfile`) if the file does not exist on disk yet, even when `sops.age.sshKeyPaths` is present. Affects both `sops-install-secrets.service` and `sops-install-secrets-for-users.service` (`neededForUsers`).
  - `home-manager/modules/programs/ssh.nix:856-863`: renders named `settings.<host>` blocks before `settings."*"`, then appends `extraConfig`; OpenSSH applies first-match-wins.
  - `nginx/default.nix:245-261`: `recommendedTlsSettings = true` emits `ssl_conf_command Groups "X25519MLKEM768:X25519:P-256:P-384";`; `services.nginx.encryptedClientHello` exists natively (`nginx 1.30.8` built against `OpenSSL 4.1.0`).
  - `hosts/yichuang/configuration.nix:30-33`: enables `services.openssh` without `modules/services/ssh` → evaluated `PasswordAuthentication = true`, `KbdInteractiveAuthentication = true`, `openFirewall = true`, classical KEX/ciphers.
  - `hosts/yirukou/configuration.nix`: `system.disableInstallerTools = true` (`nixos-rebuild` absent; deployed via `deploy .#yirukou` over SSH from `yifuwuqi`).
- **Example-tested** (local non-production checks on `yifuwuqi`):
  - `ssh-keygen -t mldsa44-ed25519` + `ssh-keygen -Y sign`/`-Y verify` (`-n git`) succeeded.
  - `nginx -t` (`1.30.8` / `OpenSSL 4.1.0`) accepted `ssl_conf_command Groups`, `ssl_conf_command Ciphersuites`, and `proxy_ssl_conf_command Groups`/`Ciphersuites`.
  - `openssl` (`3.5.9`) `genpkey -algorithm ML-DSA-87` + `req -x509` + `x509 -new -force_pubkey` succeeded without `-sha384`.
  - `samba` (`4.25.1`) `testparm` accepted `server min protocol = SMB3_11`, `server smb encrypt = required`, `server smb3 encryption algorithms = AES-256-GCM AES-256-CCM`.
  - `age 1.3.2` (`age-keygen -pq`) + `sops-install-secrets` (`filippo.io/age v1.3.1`) decrypted an `age1pq1...` test payload end-to-end.
- **Compiled / API-checked only (NOT handshake-tested yet)**:
  - `Go 1.27.4` (`prometheus 3.16.0`, `adguardhome 1.0.0`, `authelia 4.39.28`) exposes `crypto/tls.SecP384r1MLKEM1024` & `SignatureScheme.MLDSA44/65/87`; `vector 0.62.0` links `libssl.so.3` (`OpenSSL 3.5.9`). Cross-runtime `ML-DSA-87` / `SLH-DSA` mTLS handshakes are **not yet example-tested**.
  - `atticd` binary strings expose `ATTIC_SERVER_TOKEN_HS256_SECRET_BASE64` (not yet runtime-tested in `dr-recovery`).
  - `authelia 4.39.28` binary strings expose `webauthn.enable_passkey_login` and `default_2fa_method`.
- **Upstream-claimed** (inspected primary sources 2026-12-04):
  - Anthropic Nov 30, 2026 lattice papers ([PDF](https://raw.githubusercontent.com/anthropics/formal-math/main/lattices/papers/01-quasi-polynomial-quantum-algorithms.pdf)) & [CIRG Statement #1](https://cirg.org/statements/1/): galactic (`>> 2^1000` quantum ops on ML-KEM-512 / ML-DSA-44) quasi-polynomial *quantum* algorithm for structured module lattices; no classical break on ML-KEM/ML-DSA; recommends immediate PQC transition, highest supported security levels (`ML-KEM-1024`, `ML-DSA-87`), cross-foundation hybrids, and crypto agility.
  - NSA [Press Release 4662430](https://www.nsa.gov/Press-Room/Press-Releases-Statements/Press-Release-View/Article/4662430/nsa-advises-immediate-transition-to-post-quantum-cryptography-to-protect-nation/) & `PP-26-4956` (2026-12-02): urges immediate CNSA 2.0 acceleration following frontier-AI disclosures while stating no immediate widespread break. Whether its inventory list (flagging curves other than P-384/P-521 and EdDSA) implies an undisclosed classical weakness in 256-bit curves (`P-256`, `X25519`, `Ed25519`) or restates CNSA 1.0 is an **unconfirmed inference**; hedging off standalone 256-bit curves handles both.
  - Tailscale `v1.106.4` (2026-12-03, [blog](https://tailscale.com/blog/pqc-key-exchange), [changelog](https://tailscale.com/changelog)): automatic hybrid PQ WireGuard (`wg-v1-ts-pqh-v1`, `Noise IKhfs+psk2`, `X25519 + ML-KEM-768`).
  - Forgejo [`#14049`](https://codeberg.org/forgejo/forgejo/issues/14049): Go `x/crypto/ssh` key parser rejects `ssh-mldsa44-ed25519` while supporting `sk-ssh-ed25519@openssh.com`.
- **Untested proposals (must prove before cutover)**:
  - `InaccessiblePaths = [ "/home/yi/.ssh" ]` + relocated `id_ai_*` inside `dsh.service` with `bwrap` (`dsh-sandbox-local`).
  - `nginx 1.30.8` runtime group precedence when overriding `recommendedTlsSettings`'s `Groups` directive.
  - `ML-DSA-87` (and `SLH-DSA-SHA2-256f`) mTLS handshake interop across `nginx` + `prometheus` + `vector`.
  - TLS 1.3 ECH (`services.nginx.encryptedClientHello`) with Cloudflare DNS HTTPS/SVCB records.

### Fleet cryptographic inventory (2026-12-04)

| Surface                                                                                                                    | Locked package / runtime                                                                               | Current state (measured)                                                                                                                                                                                                                                                                | Quantum / AI gap                                                                                                                                                                       |
| -------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------ | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| **SSH client** (`users/assets/dotfiles/ssh/config`, `users/programs/ssh/default.nix`)                                      | `openssh 10.6p2` (`OpenSSL 3.5.9`)                                                                     | Pins classical-only `KexAlgorithms`; prefers `aes128-gcm` + CTR + `umac-64-etm`; `AddKeysToAgent yes`; `IdentitiesOnly no`; dead `Compression yes` on Cloudflare hosts; double-loaded dotfile + duplicate `IdentityFile`; passphrase-less `~/.ssh/id_ed25519` & `id_git_ed25519`.       | **Actively disables** OpenSSH 10.6's default PQ KEX (`mlkem768x25519-sha256`); weak cipher/MAC defaults; unencrypted user keys readable by `yi`-scoped AI daemons (`opencode`, `dsh`). |
| **SSH server** (`modules/services/ssh/default.nix`, `hosts/yichuang/configuration.nix`)                                    | `openssh 10.6p2` (`OpenSSL 3.5.9`)                                                                     | Mesh hosts accept classical KEX fallbacks (`diffie-hellman-group-exchange-sha256` 2048-bit bug), `aes128-gcm`, `aes*-ctr`, `zlib@openssh.com`, `ssh-ed25519`-only host key, LAN `PasswordAuthentication yes`. `yichuang` has `PasswordAuthentication = true` and `openFirewall = true`. | Classical KEX/cipher downgrade; no PQ hybrid host key; password auth open to LLM/credential guessing; `yichuang` unhardened.                                                           |
| **Git signing & forges** (`users/programs/git.nix`, `modules/services/forgejo.nix`)                                        | `openssh 10.6p2`, `forgejo-lts 15.0.12`                                                                | `gpg.format = ssh` with passphrase-less `id_git_ed25519`. Forgejo rejects `ssh-mldsa44-ed25519` (`#14049`), accepts `sk-ssh-ed25519@openssh.com`.                                                                                                                                       | Classical-only Git identity; key readable by local AI agents.                                                                                                                          |
| **SOPS secrets** (`secrets/sops.nix`, `secrets/scripts/setup-sops.sh`)                                                     | `sops 3.13.3`, `age 1.3.2`, `sops-nix` (`filippo.io/age v1.3.1`)                                       | `secrets/secrets.yaml` (in public GitHub repo + Forgejo) encrypted to classical `X25519` `age1...` derived via `ssh-to-age`.                                                                                                                                                            | **High HNDL exposure** on public Git history; SOPS identity coupled to classical SSH host key.                                                                                         |
| **Attic JWT** (`modules/services/attic/server.nix`)                                                                        | `attic-server 0-unstable-2026-07-06`                                                                   | Uses `ATTIC_SERVER_TOKEN_RS256_SECRET_BASE64` (RSA-4096).                                                                                                                                                                                                                               | Classical RSA signing where 256-bit `HS256` is built in.                                                                                                                               |
| **Edge TLS & DoT/DoH** (`modules/services/nginx/edge.nix`, `modules/services/adguardhome.nix`)                             | `nginx 1.30.8` (`OpenSSL 4.1.0`), `adguardhome 1.0.0` (`Go 1.27.4`), `lego 5.6.0`                      | `:443` and `:853` negotiate `TLSv1.3` + `X25519MLKEM768` today; `:443` still permits `TLSv1.2`, prefers `X25519MLKEM768` over `SecP384r1MLKEM1024`, uses ACME `ec256`, no ECH; `:853` negotiates `TLS_AES_128_GCM_SHA256` (Go stdlib default).                                          | TLS 1.2 downgrade drops PQ KEX; P-256 cert; plaintext SNI leaks vhost metadata to traffic classifiers.                                                                                 |
| **Internal mTLS** (`modules/services/mtls.nix`, `modules/services/nginx/local-ingress.nix`, `secrets/scripts/mtls-lib.sh`) | `nginx 1.30.8` (`OpenSSL 4.1.0`), `prometheus 3.16.0` (`Go 1.27.4`), `vector 0.62.0` (`OpenSSL 3.5.9`) | `local-ingress.nix` has `recommendedTlsSettings = false`; `:24120` allows `TLSv1.2`; `upstreamTls` does not pin `TLSv1.3` or PQ groups; `secp384r1` CA (10y) & leaves (3y).                                                                                                             | Downgradeable to TLS 1.2; classical ECDSA PKI; 3-year leaves slow crypto agility.                                                                                                      |
| **Dev certs** (`packages/dev-certs/generate.sh`)                                                                           | `openssl 3.5.9`                                                                                        | Mints `P-256` / `SHA-256` dev CA & leaf.                                                                                                                                                                                                                                                | 256-bit curve when `P-384` works in all browsers.                                                                                                                                      |
| **Overlay VPN & Tailscale SSH** (`modules/services/tailscale.nix`)                                                         | `tailscale 1.104.7` (`Go 1.27.4`)                                                                      | Classical WireGuard (`X25519` only); `yi.tailscale.ssh = true` on `yirukou`, `yifuwuqi`, `yixiaoqing`. `yirukou` WAN opens UDP `51820` with no active raw WireGuard listener.                                                                                                           | One minor release behind `v1.106.4` automatic `wg-v1-ts-pqh-v1`; stale WAN UDP `51820`.                                                                                                |
| **Cloudflare Tunnel** (`modules/services/cloudflared.nix`)                                                                 | `docker.io/cloudflare/cloudflared:latest`                                                              | Runs without `TUNNEL_POST_QUANTUM=true` / `--post-quantum`.                                                                                                                                                                                                                             | Out-of-band SSH tunnel does not enforce PQ transport.                                                                                                                                  |
| **Samba LAN shares** (`modules/services/samba/{server,client}.nix`)                                                        | `samba 4.25.1`                                                                                         | `server min protocol = SMB2_02`, `server smb encrypt = default`, client omits `seal`.                                                                                                                                                                                                   | `the.files` crosses LAN in plaintext.                                                                                                                                                  |
| **Web auth** (`modules/services/authelia.nix`)                                                                             | `authelia 4.39.28`                                                                                     | Password + `default_2fa_method = "totp"`.                                                                                                                                                                                                                                               | Password + TOTP weaker than hardware WebAuthn passkeys.                                                                                                                                |
| **Disks & swap** (`hosts/*/hardware.nix`, `secrets/scripts/bootstrap-disk.sh`)                                             | `cryptsetup 2.8.8`, `systemd 262.2`                                                                    | Plain ext4/btrfs + unencrypted swap on all 4 Linux hosts (including laptop `yixiaoqing`).                                                                                                                                                                                               | Zero encryption at rest.                                                                                                                                                               |
| **Upstream-blocked**                                                                                                       | `nix 2.35.6` / `lix 2.96.0`, `lanzaboote`, `tor`, `gluetun` (ProtonVPN), `unbound 1.26.2`              | Ed25519 NAR sigs; RSA-2048 UEFI Secure Boot; Tor `ntor-v3`; static Proton WireGuard key; plaintext WAN iterative DNS (DNSSEC validated).                                                                                                                                                | Tracked upstream; isolated and monitored rather than forked.                                                                                                                           |

## Decisions

1. **Multi-stage zero-lockout cutovers**: every stateful or identity-changing migration (SSH auth, SOPS `age1pq1`, internal mTLS CA, LUKS2) uses explicit sub-stages: **Stage A (tooling / dual-accept)** → **Stage B (provision & verify)** → **Stage C (cutover & enforce)** → **Stage D (remove legacy fallback)**. Never combine key creation with mandatory key consumption in the same deploy.
1. **Single Source of Truth (`/code-quality`)**:
   - Define SSH algorithm policy once in `modules/services/ssh/crypto.nix` (`kexAlgorithms`, `ciphers`, `macs`, `hostKeyAlgorithms`, `pubkeyAcceptedAlgorithms`) and consume it from `modules/services/ssh/default.nix`, `users/programs/ssh/default.nix` (stripping static crypto lines and duplicate `IdentityFile` from `users/assets/dotfiles/ssh/config`), and `hosts/yichuang/configuration.nix` (if `sshd` remains enabled).
   - Define shared TLS 1.3 `Groups` + `Ciphersuites` once in `modules/services/mtls.nix` (already imported by both `edge.nix` and `local-ingress.nix`).
   - Thread key paths from `secrets/keys.nix` (`keys.paths.*`) into `secrets/default.nix`, `secrets/scripts/`, `users/scripts/ai-ssh.sh`, and `modules/services/forgejo-runner.nix` instead of duplicating literal filenames.
1. **Algorithm hedging & diversity (CIRG + NSA `PP-26-4956`)**:
   - **Confidentiality first (HNDL)**: `mlkem768x25519-sha256,sntrup761x25519-sha512` for SSH (module lattice + non-cyclotomic NTRU Prime + X25519); `SecP384r1MLKEM1024:X25519MLKEM768` for TLS 1.3 (CNSA 2.0 Level-5 first); `age1pq1` for SOPS; `wg-v1-ts-pqh-v1` for Tailscale; `TUNNEL_POST_QUANTUM=true` for `cloudflared`; 256-bit AEAD everywhere (`>= 128-bit` post-Grover margin).
   - **Split-key auth (Post-AI vs Post-Quantum)**:
     - *Machine & host identities* (`sshd` host keys, `nix-builder`, `ai`, CI `deploy`): migrate to **`ssh-mldsa44-ed25519`**.
     - *Human interactive SSH & Git (`yi`)*: hardware FIDO2 **`ed25519-sk` (`-O resident -O verify-required`)** (non-extractable + physical presence against local AI theft today; accepted by OpenSSH, GitHub, Forgejo), plus optional passphrase-encrypted (`-a 128`) `id_mldsa44_ed25519` for PQ-only fleet lanes.
     - *Local AI-agent isolation*: relocate `id_ai_*` out of `/home/yi/.ssh` (e.g. `/var/lib/ai-ssh/`) and block `/home/yi/.ssh` (`InaccessiblePaths`) + unset `SSH_AUTH_SOCK` in `opencode.service` and `dsh.service` (gated on a `bwrap` smoke test).
1. **Headless-safe `ssh-agent` policy**: use `AddKeysToAgent = "15m"` on headless hosts (`yifuwuqi`, `yirukou`, `yichuang`) so key use never fails for lack of `$SSH_ASKPASS`; reserve `AddKeysToAgent = "confirm"` for desktop hosts with askpass wired (unnecessary for FIDO2 `-sk` keys that enforce touch in hardware).
1. **Non-tautological contracts & explicit trust base (`/fp-check`, `/etiquette`)**:
   - `nix/checks.nix` asserts independent policy predicates (never comparing against an imported `crypto.nix` constant). Pure-eval contracts verify Nix declarations only; wire-level negotiation is verified via `dr-recovery` VM tests and `security-monitor` probes.
   - AI agents never invoke `sops` directly (`etiquette` §6); SOPS PQ automation is verified inside `nix build .#checks.x86_64-linux.dr-recovery`, and live `sops` / `sops updatekeys` gates are strictly `(User)`.

## Phases

### Stage 1: SSH Transport, SSOT & Metadata Hardening (Worked Flagship — Zero Key Churn)

Target files: `modules/services/ssh/{crypto.nix,default.nix,dynamic.nix}`, `users/assets/dotfiles/ssh/config`, `users/programs/ssh/default.nix`, `hosts/yichuang/configuration.nix`.

#### Stage 1a — Config SSOT & hardening (pre-deploy)

- [x] `(AI)` Create `modules/services/ssh/crypto.nix` as SSOT for `kexAlgorithms = [ "mlkem768x25519-sha256" "sntrup761x25519-sha512" ]`, `ciphers = [ "chacha20-poly1305@openssh.com" "aes256-gcm@openssh.com" ]`, and `macs = [ "hmac-sha2-512-etm@openssh.com" "hmac-sha2-256-etm@openssh.com" ]`.
- [x] `(AI)` Refactor `users/assets/dotfiles/ssh/config` and `users/programs/ssh/default.nix`:
  - Remove hardcoded `KexAlgorithms`, `Ciphers`, `MACs`, duplicate `IdentityFile`, and dead `Compression yes` lines (`cloudflare.aset.love`, `ssh.workd.land`) from `users/assets/dotfiles/ssh/config`; keep non-crypto client defaults (`Compression no`, `ObscureKeystrokeTiming yes`, `IdentitiesOnly yes`, `VerifyHostKeyDNS no`, `UpdateHostKeys yes`, `ForwardAgent no`).
  - Render crypto directives from `crypto.nix` in `modules/services/ssh/default.nix` (`programs.ssh.extraConfig`) and `users/programs/ssh/default.nix` (`programs.ssh.settings."*"`) with **specific `Host` overrides placed before `Host *`** (OpenSSH first-match-wins; check whether `github.com` requires a scoped fallback before adding one).
  - Set `AddKeysToAgent = "15m"` on headless hosts (`"confirm"` only if desktop `$SSH_ASKPASS` is wired).
- [x] `(AI)` Harden `services.openssh.settings` in `modules/services/ssh/default.nix` from `crypto.nix`: pin `KexAlgorithms`, `Ciphers`, `Macs` (lists), `Compression = "no"`, and `RekeyLimit = "512M 1h"`. Retain the LAN `Match Address ${lan.cidr},!${gateway}` password block per resolved Open Question #1, and disable `services.openssh` in `hosts/yichuang/configuration.nix` per resolved Open Question #2.
- [x] `(AI)` Verify before deploy: `nix fmt -- --fail-on-change`, evaluate all 5 host toplevels (`yirukou`, `yifuwuqi`, `yitaishi`, `yixiaoqing`, `yichuang`), and verify NixOS's built-in `check-sshd-config` (`sshd -G -T`) passes on every host with `sshd` enabled.

#### Stage 1b — Staged rollout (router first, rollback-safe)

- [x] `(User)` Deploy `yirukou` first from `yifuwuqi` (`su -` → `deploy .#yirukou`, keeping an active root session open; `deploy-rs` magic rollback reverts automatically if SSH breaks).
- [x] `(User)` Switch `yifuwuqi` (`nh os switch /home/yi/the.files/nixos`), then `yitaishi`, `yixiaoqing`, and `yichuang`. `yifuwuqi`, `yirukou`, and `yitaishi` verified 2026-12-05. `yixiaoqing` and `yichuang` skipped the same day.
- [x] `(AI)` Live-verify via `ssh -G yifuwuqi`, `ssh -G cloudflare.aset.love` (no classical KEX/CTR/128-bit/`umac-64`, `compression no`, `obscurekeystroketiming yes`, no duplicate `identityfile` entries), and `ssh-audit -n -p 24212 10.42.0.2` + `10.42.0.1` (`0` warnings/failures on KEX/ciphers/MACs/compression).

### Stage 2: Overlays, Tunnels & LAN Transport (`Tailscale`, `cloudflared`, `Samba`)

Target files: `flake.lock` (or `nix/overlays.nix`), `modules/services/cloudflared.nix`, `modules/services/samba/{server,client}.nix`, `hosts/yirukou/networking/firewall.nix`, `nix/checks.nix`.

- [x] `(AI)` Bump `pkgs.tailscale` to `>= 1.106.4` (via `flake.lock` update once `nixos-unstable` carries `1.106.4+`, or a narrow temporary overlay) for automatic hybrid PQ WireGuard (`wg-v1-ts-pqh-v1` = `X25519 + ML-KEM-768`, covering Tailscale SSH transport too).
- [x] `(AI)` Enable `TUNNEL_POST_QUANTUM = "true";` in `modules/services/cloudflared.nix`.
- [x] `(AI)` Enforce 256-bit AEAD SMB3.1.1 in `modules/services/samba/server.nix` (`"server min protocol" = "SMB3_11";`, `"server smb encrypt" = "required";`, `"server smb3 encryption algorithms" = "AES-256-GCM AES-256-CCM";`) and add `"seal"` to `mountCommonOptions` in `modules/services/samba/client.nix`.
- [x] `(AI)` Audit stale WAN UDP `51820` rule in `hosts/yirukou/networking/firewall.nix` + `nix/checks.nix` (`edge-no-tcp`, `listener-exposure`) and remove if unused. Verify with `nix fmt -- --fail-on-change` and `nix build --no-link .#checks.x86_64-linux.contracts` + host toplevel evals. User skipped the contracts build and the remaining toplevel evals on 2026-12-05.
- [x] `(User)` Deploy `yirukou` (`deploy .#yirukou`) and switch `yifuwuqi` and `yitaishi` (`yixiaoqing` and `yichuang` skipped 2026-12-05). Pairwise `wg-v1-ts-pqh-v1` activates once both peers run `>= 1.106.4`.
- [x] `(AI)` Verify `tailscale status --json` reports `"Protocol": "wg-v1-ts-pqh-v1"` between mesh peers and `journalctl -u podman-cloudflared --no-pager -n 50` confirms post-quantum tunnel registration.
- [x] `(User)` Verify active Samba LAN encryption as root on `yifuwuqi`. Samba `4.25.1` has no `-e`; the default table's Encryption column, or `smbstatus --json` field `encryption.cipher`, shows `AES-256-GCM` once a client is connected. Session `660062874` (`the.files`, 2026-12-05 21:00 −03): `AES-256-GCM`, `degree` `full`.

### Stage 3: SOPS Hybrid PQ (`age1pq1`) & Attic `HS256` (Multi-Stage Zero-Outage Cutover)

Target files: `secrets/{default.nix,sops.nix,keys.nix,test.nix,scripts/setup-sops.sh,scripts/sync-secrets.sh}`, `.sops.yaml`, `modules/services/attic/server.nix`, `docs/src/services/secrets.md`.

#### Stage 3a — Add PQ key tooling only (do NOT enable `sops.age.keyFile` yet)

- [x] `(AI)` Add `pkgs.age` to `secrets/default.nix` (`steps`), create `secrets/scripts/ensure-age-pq-key.sh` generating `/persist/keys/sops/age-pq.key` (`age-keygen -pq`, `0600 root:root`), wire it into `secrets/scripts/setup-sops.sh` (printing `host.agePq`), and add `keys.paths.sopsAgePqKey = "/persist/keys/sops/age-pq.key"` in `secrets/keys.nix`. Leave `secrets/sops.nix` untouched in this stage so `sops-install-secrets` never fails on a missing keyfile.
- [x] `(AI)` Verify `nix build --no-link .#packages.x86_64-linux.secrets` and `nix fmt -- --fail-on-change`. Both passed 2026-12-05; `deadnix` and `statix check` on `secrets/default.nix` and `secrets/keys.nix` were clean. `secrets/sops.nix` is unchanged.

#### Stage 3b — Mint PQ age identities across all 4 keyed hosts

- [x] `(User)` Run `nix run .#secrets` as root on `yifuwuqi`, `yirukou`, `yitaishi`, and `yixiaoqing` to create `/persist/keys/sops/age-pq.key` (`0600 root:root`) on every keyed host and record the 4 printed `age1pq1...` public recipients. `yifuwuqi`, `yirukou`, and `yitaishi` printed theirs on 2026-12-05. Key files were not opened. `yixiaoqing` and `yichuang` skipped; `host.agePq = null` until they mint.

`yifuwuqi` `host.agePq`:

```
age1pq17p6rgjlrnyt5vhkqtjqmagkx3fzq58849jr7ywen3su63sfx5m93dafhys2wk07kng56665lraevdqxxs8x9gmr3x896w49wxaum6gn9w24gyre3vullk7zv3us42tk2hjkxtx8ky6tncavpv572z3um49p6kcw8qmyek8z34frerc5q0ng6xzu8svwgcp3vtlas7sdvxsytv5pssc3lt4g45pyrcc4tst5hzk7xavgu4s4has4jc7sy8gjxssqjrf4nzj6tysshxmvec6mtw2spf9lz9ffh9pghs5kezwww3nhsz72vqufz3z9m8ry936qjp34ml3sctdfpzlkq4zg4ws93f02v56mfl2uksmeq52yy47ynestumpk7f746c2q9xtkcq85zpsuc24p9qje25acm83tfhrqeqvr8f3s9tympj3jqufgurj04y4wjyxmu0s9tq9d8y8f8x0444f5ghzl3xs4pcx5vd3c2989a8xuy3txwwyv40pcxsem5jjumtr2q6wkg474dezz8j0sswuuk3fq8mgjyvxrl24zptnkpx4u5d9tywsjf5axxpwq23pfp88qzyfzjaztlfsd52lfy3d3qqalzk04gftz0lkexra96afd4djea4nyxv7n5y6nmtrdkrwvhnmu9klfnvkcl52tzxfvxhreyrrxq4z44tj4zyq5ycqaurez453p8ef5hz93pdcfarjqpghtp9hru4gj0yq099scy9d2t3qt2wed8gjvet9k3glx8c8pe2rgs323f3gkfyr8g9qmt5d9su5dfgcr0q4a05z7wwpy95xk9ye0nczwgrq57lz2aggj4fkj99mexz0qy5hqrj5ltxdm7nkdhvec39c6jql3nqgwymep0w0e3fgxhdavwjux9xxql02225dkttay2rtz7y7egv3czjgjvv3ntxampzl0zzthu67n5syvjhkx8fhx6w7navl2427tw9zfn3wem2mqhr3nax5nmkaplsgvrptph4v5r5w8kewgtu4q73zghts2hqk0z4j3apxm5yek8gkpellf5hfzsq5ejqn078s9d4dxteuq8mxpsnf9wpzkzgefj4k6pj4kz3ednezah93x7kcavyvnqfusk75jx0vults4xj967wppf5jrzrwvspa57shfvavzgakky5n5zn243s4sqwusncv45yfmcres68wxvn0pe5ndv2gtmk69msq78kpje4whx98lh224h99uzzku95gvennn200hcudduzearspt69aukvx0nvt6ttyqrzprn0898xruf2cwfv9cl5qthw7tsq3u3p40c9s3jnyny52lcmje85798hltpdpa3qldrjas4uwsnqqyejscu230fvgz0dfv284j53jy9dacpw5q4z8njuy2wjeumkffeg2t6jzh5xsep52sznuslry6j630xv5kxy0l6zy0wssyukfa5h8x9jdy3wsup8duh0xvz7e6p6z69pchyd35nexl54yfsdq9g50xnvdqcy2957nzxnzsj9ywgt3xsc9qep0dyzpssgzax743jvrnffwkvqlk64y8882p975nc5h5cn9npk468vqtt04nsvrmrxj59je35ev88j55x45mqw6ynu69ke7mgzhkd88xknqfp9gvy5wh2kf0a9zr9vy9667v5gu9q0gtq26xd9nz46v72ygruc65yc5k2dg0e5zjxk7tucmrc0fn6rjhswtx6rtsrld7wtauzpq2cwlt8p40se04m6h9ljwkzu7qxyddegzf6sryud0zd9w9q92rnthpm8046tppmwu2zqfx27pcnsrlcvh735rv8eyvcu7lyl9rpf4sldug76zsku0qjcn7cfza9e8xu007e8yyumua40znncxl65xe8t2xtj8l74f2hy2jsz62r0ecr2laguxkrz5qvfvrhru8mvt9u
```

`yirukou` `host.agePq`:

```
age1pq1ugvjms9kkdkxsvpzk9fpdgjmwsms7wn5qusvxxwmj68ej7sax8yeurrmk3jakmynn23akwjnmraq3qsn3sxl8zpkzf7k6va4yzvymgk53phawxg6efwwwujrwf7xs24zfx850zwsmpmd927xm6zp8jx3qpwwdsc3qfqnrkx2rh39l7n5jgwkj7ds9f9c9kfn0advw6a3ya8ytrwwu89lkvdj47rhrgkxevy72fxuldj80ty8gs23n0e82lm4kd96kxfyu5azldkxrjwf8l4jzjdrav4eac5y63zes2pujctjgutvce83z3e6wuv8kq9kkxsktglm3zsfuezqmzqenc2m4h97vya5u7xq87slffuqp4h6ru69x4vzz9ruy22ms7rcgck6sc0ayez5tqhpre7wtfgu2ev4vpmg560tydacjjdpmys4fgaqtrhtx2pherzqdd5g6wxykmez0dnhk3tcz6f6slyr6uzppa3q07fx29tsxd4xvqsrq8wy4ncgp2fv5tpt3gr0zp6a3lwghwnkvruaqheamw3vvytu8hu4kynqdxsagcjjxpzxq4qk4c7xx4m2kq6md2hzlfg9awcred6z4n7vj9g8prc6lp09u9rv5m5nuts39cfcjt5avpwz22ywrjyk08jz4jltzyy8cfvtta3fzq4udeuqjm88sc4rmdnzawrpqac9rc8enk5tqtx6hfdtvx5054fzq80k522ktym0zwtfqv6nner2jmgcst62d34thy7wucnjxpqp3wprp2lqz6w83s749jtp82sngycxceuewg0d665rgf995kn84jc4zj962c8r9jjsklyzw6z5c3wujl43rxnpwfl2lepzwemk9wps8am78daflxtzzcetnxa3ay0uv7fh4r68xwm8gj2p7yfkww6egfw52mqjqxx5l7zwydrvmk8p5e88qk0dqylgx227d64ja32gjewx5h7shduenejynwe9zz3y9syh3960ypsfx9dkayd9dy5rzj09wmdh4xpgejykclmujdv6xhfr32yvwgclerrd45dptxgctz6jnwj2t0r3jarrayz8supjv5mk83tcwefyvu2xgl22l7tvkfqmpw5u7crf86pdg9pc2t4nsp58p2tk9gcnxqfk2n5e7le5t6e6wzen2ppn9dm90nj4swwqhrcmkza4qyc8m7pvj2xf8pl3wrvqktnqdqzu6t9nrpdzvrgrhu25gfsfrpgqk3x9ln55fq3ksjdwjdfmyrr6a59hl2z5lslqz8aqstkhkqkfcgmf99xg039nyvrv2v6w32nr62mkwsq3etpcrue7znmxkazfk4qzlvmrg2j2wese2aes0d7j4gnnn5q45c28kdn755x4pgj2qy3uzryq6ms6v24qqtclm9ppcqgsecxg6csndcv2s6vlu44025evqvmptm43xj3ngkchtyrayfcuclcnyu74zp0sqycv64jrj7m5z5xyqfneck9xj9j07lp2pjzd7jf89mxsfkd0hws0xxnqra7gf44qkaxsen3rtnzg538acsgtm0fnhpch5609hxn3apeqypss3u3tnajerjh6prdsvhxz6e46e7vhuvnufjlmygpfhqqfk43a2jevj5g6p28r2d4cgckd3znjkyessdn4tc5xsag0lnyezuyl2xajpg5kexd5c3ufsps9lxuxnefh34a2tw4hw3y56puu262n7jmesua64rslhj4jlp7yh2d9pze6j4afv8zuvefccg6ts4w0t3u9fmcfff4mpfwz6chwy3qxw068lsgpdxrq50d5ggnpr6v70r2txmn9vq4rzt8ljxe96f400hh0ugsrkkt42wkd4p8x579vs4702kxhaf445tsmcxeluhw6rr959cwpccvxx0nu2cfc2qkyqj050pekt4n446qu8kgcpw60ty8ftke9
```

`yitaishi` `host.agePq`:

```
age1pq103426u6xhucstgjv9grzzfnxtk55kgemzg3kz2z0l99sntrj40pzdxcpcxa8w09z9x83qwq56c9cx37cwjqkvqdwdwc5ts38hffz98l3ruxgqhdr655pwlzp204j6ffz3d9c02c7xk3yw9am70fjwakp4sqec9xx6wy9afz5chufx3n9e2n5vlweurrrrtyknnfkfld6w6w3sg32y4l93q3wjh3jdmlmsq6rkssf0qeysk3x974m6syncfcas54qhvh0dj5uls6cmqec5hhrz62erpp2zqfyzkut20yg9qamf0et7pd7k4gpsvg3mvjts045hx7nrs5tfy6z542un5uj2w3pkc6nygvltvvs0ts6lc52qkkmttu5sk68hgndnyyhn3vxrwl7w48plwnsgrxwwt4mx4z39s8njmzvxwlyk7ur0g5rwawvha243p8a6vllnvq379c6ylrxeucsf045tp7ga74mn3y30mnvrrzqrny6pqhkekk8htkxcj4et4svwwqwcyt0gwgcraecdtg9z3m4gqlrg567d3q8gtgy0gpvr4cr0zzg226tr27th3gu9zafvkrg9qwtcagun64qwy9ep0shjgauhxmt2fk68eygmjsncnqqeljcvm4vjdf6swfqm6c3jghupskueng9yq2w5jvyv4ay5adh50e3k9306pahgaaykayzzg8g0a608tnghs7nz69zaxafltu8tv0c0z7urd6ayutnwjqfwzjmg6j292lnks8n7sdqw7usshq4qeg00g3zwjk460qfh3drtc7vqtusj8zshpnydzqrpu49vavshzqfk4z58fvuhp66s7rm3n0jpsw0ss4cxkw9a6q02njrczkyjjdsklqnk982a9skcfcq4zrv9jhp4pcjmql962epazqn0y3ywl2cpt66zgf03dzd5x5545lejz0vzcpduky0jju7tzcy899gqkkxqlqv547edgml6zak3mw6njvwclkeesl2zxre3uk8xpyqeurepvv763pdwecklmjuvfz33mzlxtj4y8p74px8nwdslyux0w49206xw2g7z2qfhyjxxjafz4h4cvxra9v08uase7ns495ytqtvqwgmqz524yzanp9q9x7uyx0crsfrux45uspgh2xxrjxn0f3x2fpvcktlakycezxf7cng5g36sh2nuxqvsuqf3vdphlxn4vl73gg8xrp3kavme6c2f7rmtd8hxvrxw486q3g7ywmyc66vwf2zjdf9mju4vzp60hz3zrxgy8as4xs9rjayx3t5pdxvxweqwug82jmdu62e9urmrqpms6jsdw7jt80kzzdmaczwfrnhy9v6h6t6w4gejqnaudmjaqs92fn6twmmx2e9v4fk00pd4aktcc6ftgs4r0wsy2zfjjad57rx2x3kch7m3zxc5ytd5kt4duy9erqqxmmj3v3dapkm0nq3mszm4xr8xktxsnzw57w9hm9sdf29l9tqh4lnsw82ja5pqajvswu6dpp6gmgcgeh5ydgmwet6urjm0g8qhpmwt83nykxkv2ncm83r9trkp3nzk949c600qtx9q9nhkz8mxd622t63c36a6gfn3rgrexntfekgyezzhfve9jzum7448n3cs5jchrrl8g40lwm6zhnjpl6f2gefq2glcst4mjechwfzuxdrch23k5a6g4z3rkjnfw9ngh34n07k2hq770yna7r2nkjstl2pn77vkyg3gnqy45cthaq8y7kv4r5f8yr7zzwm6vy7h9pe5tu8tt0hzp3daf27vyaccg72emyxkvyqsys96de0tyylzn4kvd2qjggwn26q99z2gsx2uzmvlr4ce9446mw6cndlry8a99flsufde98e8smmv93v0q9q35vavy7emsua9m5hs6dhm7a2f42nxjqdg35t4f59a2yt3euqxcavmr6s
```

`yixiaoqing` `host.agePq`: placeholder (`null` in `secrets/keys.nix`).

`yichuang` `host.agePq`: placeholder (`null` in `secrets/keys.nix`). Not a keyed SOPS host.

#### Stage 3c — Enable dual-key decryption (`age.keyFile` + `age.sshKeyPaths`) & VM test

- [x] `(AI)` Register the 4 `host.agePq` recipients in `secrets/keys.nix`, update `sopsYaml` / `sopsYamlFor` to emit `age1pq1...`, set `sops.age.keyFile = keys.paths.sopsAgePqKey` in `secrets/sops.nix` (retaining `sops.age.sshKeyPaths` during rekey), update `modules/services/attic/server.nix` docs for `ATTIC_SERVER_TOKEN_HS256_SECRET_BASE64`, and update `secrets/test.nix` (`dr-recovery`) to exercise `ensure-age-pq-key`, `age1pq1` rekeying, and `ATTIC_SERVER_TOKEN_HS256_SECRET_BASE64` inside the VM. `yixiaoqing` and `yichuang` are `null` placeholders, so `keyFile` stays unset there.
- [x] `(AI)` Verify `nix build --no-link .#checks.x86_64-linux.dr-recovery` passes end-to-end and evaluate all host toplevels. Passed 2026-12-05. All five toplevel drv paths evaluated.
- [x] `(User)` Deploy `yirukou`, `yifuwuqi`, and `yitaishi` so each `sops-install-secrets` loads `/persist/keys/sops/age-pq.key` alongside the legacy key. `yixiaoqing` and `yichuang` stay out of this deploy. Verified 2026-12-05 21:43–21:44 −03: all three `active`/`success`, manifest `ageKeyFile` is `/persist/keys/sops/age-pq.key`, and `ageSshKeyPaths` still lists the host ssh key.

#### Stage 3d — Rekey `secrets/secrets.yaml` to `age1pq1` & rotate exposed secrets

- [x] `(User)` As root on `yifuwuqi`: run `nix run .#secrets` (regenerates `.sops.yaml` with `age1pq1...` recipients), then `sops updatekeys -y secrets/secrets.yaml` (decrypts with existing root `SOPS_AGE_KEY` and re-encrypts to `.sops.yaml`'s `age1pq1...` recipients), then `nix run .#secrets` to sync `/persist/keys/sops/secrets.yaml`, and verify decryption via `SOPS_AGE_KEY_FILE=/persist/keys/sops/age-pq.key` (before dropping the old fallback). User reported `decrypt-ok` 2026-12-05. `.sops.yaml` has 3 `age1pq1` recipients and 4 classical ones.
- [x] `(User)` Sync `/persist/keys/sops/secrets.yaml` (`0600 root:root`, via `nix run .#secrets` on repo hosts or out-of-band copy to `yirukou`) and restart/verify `sops-install-secrets.service` on `yirukou`, `yitaishi`, and `yixiaoqing`. `yirukou` restarted 2026-12-05 21:53:16 −03 (`active`/`success`) while `sshKeyPaths` was still set. The 22:23 deploy proved that file does not decrypt with `age-pq.key` alone. `yitaishi` and `yixiaoqing` skipped the same night.
- [x] `(User)` Rotate long-lived SOPS secrets previously committed under classical X25519 (API/tunnel/VPN/deploy tokens + switch `tokens/attic-server-jwt-env` to `ATTIC_SERVER_TOKEN_HS256_SECRET_BASE64` + fresh `attic-push-token`; keep DB-coupled keys `authelia/storage-encryption-key` and `grafana/secret-key` unless intentionally re-encrypting DB state). Attic half done 2026-12-05 22:01 −03: HS256 only, new push token, `decrypt-ok`, `atticd` `active`. External API/tunnel/VPN/runner tokens skipped the same night.

#### Stage 3e — Drop classical `ssh-to-age` fallback

- [x] `(AI)` Remove `sops.age.sshKeyPaths` and root zsh `ssh-to-age` export from `secrets/sops.nix` (export `SOPS_AGE_KEY_FILE=${keys.paths.sopsAgePqKey}` for root zsh instead), update `docs/src/services/secrets.md`, and pass `nix build --no-link .#checks.x86_64-linux.dr-recovery`. No host exceptions: `keyFile` is always set and `sshKeyPaths` is always empty; a missing key or unrekeyed ciphertext fails activation. Done 2026-12-05. `dr-recovery` encrypts its first ciphertext to the pq recipient.
- [x] `(User)` On every host that still lacks the rekeyed file or a live `age-pq.key` (`yirukou`, `yitaishi`, `yixiaoqing` as needed): mint if needed (`nix run .#secrets`), install the rekeyed `secrets/secrets.yaml`, prove `env -u HOME -u XDG_CONFIG_HOME -u SOPS_AGE_KEY SOPS_AGE_KEY_FILE=/persist/keys/sops/age-pq.key sops -d /persist/keys/sops/secrets.yaml >/dev/null && echo decrypt-ok`, then deploy/switch. `yirukou` done 2026-12-05 23:38:50 −03 (`system-219-link`, pq key only). `yifuwuqi` already on `system-1492-link` since 22:21:52 −03 (pq key only). `yitaishi` done 2026-12-06 08:19:54 −03 (`system-895-link`, deployed from `yifuwuqi`): two attempts rolled back while `/persist` still held the pre-rekey fleet file; `nix run .#secrets` on `yitaishi` refreshed it to the local dummy ciphertext and the next attempt stuck — `sops-install-secrets` success, manifest `ageSshKeyPaths: []`, no SSH host-key import. It never held `passwords/yi` (not in its manifest). `yixiaoqing` done 2026-12-06 09:18:40 −03 (`system-974-link`): first switch fatalled on the same stale `/persist` file, a broken empty refresh made it worse, and the fix was a minimal ciphertext (`passwords/yi`, `samba/credentials/yi` real, `tokens/deepseek` dummy) minted on `yifuwuqi` and scp'd over host-key SSH. Operational traps hit: registering a recipient in `secrets/keys.nix` feeds `.sops.yaml` creation rules only — existing ciphertext is untouched until re-encrypted; sops's legacy `--encrypt` pre-loads creation rules for the input path (main.go ~1944), so the plaintext must match `(/persist/keys/sops|secrets)/.*\.yaml$` or `--age` recipients never apply.

### Stage 4: SSH Hybrid PQ Authentication & Post-AI Key Isolation (Multi-Stage)

Target files: `modules/services/ssh/{crypto.nix,default.nix,known-hosts.nix,dynamic.nix}`, `secrets/{keys.nix,default.nix,scripts/ensure-host-key.sh,scripts/ensure-user-key.sh,scripts/ensure-ci-key.sh,scripts/setup-sops.sh}`, `modules/distributed-builds.nix`, `modules/services/forgejo-runner.nix`, `modules/services/{opencode.nix,dsh/default.nix}`, `users/{programs/ssh/default.nix,programs/git.nix,scripts/ai-ssh.sh}`.

#### Stage 4a — Tooling & dual `known_hosts` preparation

- [x] `(AI)` Add `keys.paths.sshHostPqKey = "/persist/keys/ssh/ssh_host_mldsa44_ed25519_key"`, `keys.paths.aiSshKey = "/var/lib/ai-ssh/id_ai_mldsa44_ed25519"` (relocated outside `/home/yi/.ssh`), and `keys.paths.ciDeployKey` in `secrets/keys.nix`; thread them into `secrets/scripts/{ensure-host-key,ensure-user-key,ensure-ci-key,setup-sops}.sh` (updating `ensure-ci-key.sh:17` regex to match `ssh-mldsa44-ed25519`). Done 2026-12-06. `ensure-host-key`/`ensure-user-key` take an optional `type` (default `ed25519`; only the classical key migrates from `/etc/ssh`, PQ always mints fresh — dr-recovery's 2-arg calls stay valid). `ensure-ci-key` registration regex accepts both types, mints `mldsa44-ed25519`, tmpfs key renamed `deploy`. `setup-sops` mints the PQ host key + `/var/lib/ai-ssh/id_ai_mldsa44_ed25519` (`yi:yi 0700` dir) and prints `host sshPq` / `ai sshPq` for Stage 4b. Verified: `nix fmt -- --fail-on-change`, `nix build --no-link .#packages.x86_64-linux.secrets`, `.#checks.x86_64-linux.contracts`, and all 5 toplevel evals pass.
- [x] `(AI)` Guard both host keys in `systemd.services.sshd.preStart` and set `services.openssh.generateHostKeys = false` in `modules/services/ssh/default.nix` (prevents `sshd-keygen.service` from auto-minting unregistered PQ host keys). Keep `hostKeys` on `ed25519` alone until Stage 4b finishes. Done 2026-12-06. `preStart` fatals on any missing `services.openssh.hostKeys` entry, so the PQ key becomes fatal exactly when 4c adds it to `hostKeys` — a 4a deploy cannot lock out a host that has not minted yet (zero-lockout; a hard PQ check now would break every sshd restart before 4b runs). Same verification as above; dr-recovery does not import the ssh module so its first-boot key generation is untouched.

#### Stage 4b — Mint PQ host & `ai` keys on every mesh host

- [ ] `(User)` Run `nix run .#secrets` as root on `yifuwuqi`, `yirukou`, `yitaishi`, `yixiaoqing` to mint `ssh_host_mldsa44_ed25519_key` and `id_ai_mldsa44_ed25519`; paste printed public keys (`host.sshPq`, `ai.sshPq`) into `secrets/keys.nix`.

#### Stage 4c — Activate dual host keys (`mldsa44-ed25519` + `ed25519`)

- [ ] `(AI)` Emit both `ssh` and `sshPq` in `modules/services/ssh/known-hosts.nix`, add `{ path = keys.paths.sshHostPqKey; type = "mldsa44-ed25519"; }` to `services.openssh.hostKeys`, and set `HostKeyAlgorithms` / `PubkeyAcceptedAlgorithms` as **comma-separated strings** (from `crypto.nix`, `ssh-mldsa44-ed25519` first, `sk-ssh-ed25519@openssh.com` second, `ssh-ed25519` third during transition). Pass `check-sshd-config` on all hosts.
- [ ] `(User)` Deploy `yirukou` (`deploy .#yirukou`), then switch `yifuwuqi`, `yitaishi`, `yixiaoqing`, `yichuang`; verify `ssh -vv yifuwuqi true` negotiates `mlkem768x25519-sha256` + `ssh-mldsa44-ed25519`.

#### Stage 4d — Post-AI local key boundary (`opencode`, `dsh`, FIDO2 `-sk`)

- [ ] `(AI)` Move `ai-ssh` client key path (`users/scripts/ai-ssh.sh`) to `/var/lib/ai-ssh/` (`0640 root:yi` or `yi:yi`), isolate `opencode.service` and `dsh.service` from `/home/yi/.ssh` (`InaccessiblePaths = [ "/home/yi/.ssh" ]` + unset `SSH_AUTH_SOCK`), and verify inside `dsh`'s `bwrap` sandbox that `/home/yi/.ssh` is inaccessible while `ai-ssh yirukou hostname` and sandboxed bash commands succeed.
- [ ] `(User)` Enroll primary + backup hardware FIDO2 resident keys (`ssh-keygen -t ed25519-sk -O resident -O verify-required -f ~/.ssh/id_ed25519_sk`) for `yi` SSH + Git (`github.com` & `forgejo.aset.love`) — or, per Open Question #3, encrypt software `id_mldsa44_ed25519` with `ssh-keygen -p -a 128` — register public keys in `secrets/keys.nix`, and delete passphrase-less `~/.ssh/id_ed25519`.
- [ ] `(User)` Rotate CI `keys/deploy` (`nix run .#secrets -- --rotate`) to `mldsa44-ed25519`, ingest into SOPS, and update `modules/services/forgejo-runner.nix:65-71` (`keys.paths.ciDeployKey`) + `modules/distributed-builds.nix` (`sshKey = keys.paths.sshHostPqKey`).

#### Stage 4e — Retire classical-only fleet host/machine auth

- [ ] `(AI)` Drop `ssh-ed25519` from fleet `HostKeyAlgorithms` and from `nix-builder` / `ai` `authorizedKeys`, update `docs/src/services/{secrets,ai-ssh}.md`, and verify `ai-gate` + `contracts` + `check-sshd-config`.
- [ ] `(User)` Deploy fleet and verify `ai-ssh yirukou hostname`, distributed build on `yitaishi`, Forgejo CI deploy, and `git commit` signature verification.

### Stage 5: TLS Edge, Internal mTLS PKI (`ML-DSA-87`) & Dev Certs (Multi-Stage)

Target files: `modules/services/mtls.nix`, `modules/services/nginx/{edge.nix,local-ingress.nix}`, `secrets/scripts/mtls-lib.sh`, `secrets/test.nix`, `packages/dev-certs/generate.sh`.

#### Stage 5a — TLS 1.3 transport hardening & `P-384` external/dev certs

- [ ] `(AI)` Define shared TLS 1.3 profile SSOT in `modules/services/mtls.nix` (`groups = "SecP384r1MLKEM1024:X25519MLKEM768"`, `ciphersuites = "TLS_AES_256_GCM_SHA384:TLS_CHACHA20_POLY1305_SHA256"`):
  - `local-ingress.nix`: set `sslProtocols = "TLSv1.3"`, emit a single unambiguous `ssl_conf_command Groups` + `Ciphersuites` (avoid duplicate `Groups` from `recommendedTlsSettings` or verify precedence in loopback probe), plus `ssl_session_cache`/`ssl_session_timeout`.
  - `mtls.nix` (`upstreamTls`): add `proxy_ssl_protocols TLSv1.3;`, `proxy_ssl_conf_command Groups`, `proxy_ssl_conf_command Ciphersuites`.
  - `edge.nix`: set `security.acme.certs.${baseDomain}.keyType = "ec384"`, enforce `sslProtocols = "TLSv1.3"` (pending Open Question #6), and set edge `Groups "SecP384r1MLKEM1024:X25519MLKEM768:secp384r1:X25519"` + `Ciphersuites` (verifying group precedence via loopback `openssl s_client`).
  - `packages/dev-certs/generate.sh`: upgrade `P-256` / `-sha256` → `secp384r1` / `-sha384`.
- [ ] `(User)` Deploy `yirukou` + `yifuwuqi` and trigger ACME renewal (`systemctl start acme-order-renew-aset.love.service` on `yirukou`).
- [ ] `(AI)` Live-verify with `openssl s_client` on `10.42.0.1:443` and `10.42.0.2:24120`: `TLSv1.3`, `TLS_AES_256_GCM_SHA384`, `SecP384r1MLKEM1024`, `ec384` leaf on `:443`, `TLSv1.2` rejected on `:24120`.

#### Stage 5b — Isolated `ML-DSA-87` / `SLH-DSA` mTLS interop proof

- [ ] `(AI)` Run a local loopback interop test (upgrading compiled/API-checked → example-tested!) serving an `ML-DSA-87` CA + server/client certs (and separately testing `SLH-DSA-SHA2-256f`) across locked `nginx 1.30.8` (`OpenSSL 4.1.0`), `prometheus 3.16.0` (`Go 1.27.4`), and `vector 0.62.0` (`OpenSSL 3.5.9`), verifying IP + DNS SAN validation and `$ssl_client_s_dn` matching.

#### Stage 5c — Internal mTLS PQ CA cutover

- [ ] `(AI)` Update `secrets/scripts/mtls-lib.sh` to mint `ML-DSA-87` (or `SLH-DSA-SHA2-256f` if Stage 5b proves full interop across all 3 runtimes) CA + 365-day leaves (dropping `-sha384` on `openssl req`/`x509`), add a `mtls-pki-rekey-ca` path or runbook step for atomic CA replacement, and verify inside `nix build --no-link .#checks.x86_64-linux.dr-recovery`.
- [ ] `(User)` Perform atomic mTLS CA cutover on `yifuwuqi` (back up `/persist/keys/mtls/`, remove old `service-ca.{crt,key}` + leaves, run `nix run .#secrets` to mint & push PQ CA + leaves to `yirukou`, reload/restart `nginx`, `prometheus`, `vector` on both hosts).
- [ ] `(AI)` Live-verify `openssl s_client` on `10.42.0.2:24120` shows `ML-DSA-87` server cert, all Prometheus scrape targets UP, and Vector Loki logs flowing from `yirukou`.

#### Stage 5d — Optional TLS 1.3 ECH (pending Open Question #6)

- [ ] `(AI)` Prototype `services.nginx.encryptedClientHello` on `yirukou` (`publicName`, key rotation timer, Cloudflare DNS HTTPS/SVCB `ech=` record procedure) and verify ECH handshake before enabling.

### Stage 6: Identity Hardening, Data-at-Rest (LUKS2) & Upstream-Tracked Surfaces

Target files: `modules/services/authelia.nix`, `secrets/scripts/bootstrap-disk.sh`, `hosts/*/hardware.nix`, `hosts/*/boot.nix`, `docs/src/hardware/bootstrap-runbook.md`.

#### Stage 6a — Authelia WebAuthn passkeys

- [ ] `(AI)` Enable WebAuthn in `modules/services/authelia.nix` (`default_2fa_method = "webauthn"`, keeping TOTP as recovery fallback) and verify Argon2id defaults (`memory >= 65536 KiB`, `iterations >= 3`, `parallelism = 4`).
- [ ] `(User)` Switch `yifuwuqi`, enroll primary + backup FIDO2 keys in Authelia WebAuthn, and verify gated vhost login.

#### Stage 6b — LUKS2 template & `yixiaoqing` disk encryption

- [ ] `(AI)` Add opt-in `--encrypt` mode to `secrets/scripts/bootstrap-disk.sh` (`cryptsetup luksFormat --type luks2 --cipher aes-xts-plain64 --key-size 512 --hash sha512 --pbkdf argon2id --pbkdf-memory 1048576 --pbkdf-parallel 4` + encrypted swap) and document `systemd-cryptenroll --tpm2-device=auto --tpm2-with-pin=yes` / `--fido2-device=auto` in `docs/src/hardware/bootstrap-runbook.md`. (Note: `docs/src/plans/impermanence-yirukou-plan.md` is an in-place zero-repartitioning Ext4→`/persist` migration, separate from LUKS2 disk reprovisioning.)
- [ ] `(User)` Schedule maintenance window to reprovision `yixiaoqing` (highest physical-theft exposure) onto LUKS2 + TPM2-PIN/FIDO2; apply to `yitaishi` / servers on next planned disk reprovision.

#### Stage 6c — Upstream-blocked tracker

- [ ] `(AI)` Track upstream PQ readiness without unsupported forks: Nix/Lix NAR signatures (`Ed25519`), UEFI Secure Boot (`lanzaboote`, RSA-2048 firmware keys), Forgejo Go `x/crypto/ssh` (`#14049`), Tor (`ntor-v3`), Gluetun/ProtonVPN WireGuard PSK, AdGuardHome DoT `TLS_AES_128_GCM_SHA256` Go stdlib preference, and Unbound WAN recursion privacy (Open Question #5).

### Stage 7: Independent Pure-Eval Contracts & Continuous Monitoring

Target files: `nix/checks.nix`, `modules/services/monitoring/security-monitor/`.

- [ ] `(AI)` Add **independent** (non-tautological) pure-eval contracts to `nix/checks.nix` covering all 5 hosts (including `yichuang`):
  - `crypto-ssh`: assert every enabled host's `sshd` `KexAlgorithms` and rendered client `KexAlgorithms` match `^(mlkem768|sntrup761)`, `Ciphers` ⊆ `{chacha20-poly1305@openssh.com, aes256-gcm@openssh.com}`, `Compression == "no"`, `ObscureKeystrokeTiming yes`, global `PasswordAuthentication no`, and no password exception beyond the documented LAN `Match Address` block.
  - `crypto-tls`: assert `:24120` listeners and `upstreamTls` enforce `TLSv1.3` + PQ `Groups`, `edge.nix` uses ACME `ec384`, and `cloudflared` sets `TUNNEL_POST_QUANTUM=true`.
  - `crypto-lan`: assert Samba sets `SMB3_11`, `server smb encrypt = required`, 256-bit ciphers, and client `seal`.
  - `crypto-sops`: assert `sops.age.keyFile` is set and `sops.age.sshKeyPaths == []` (enabled after Stage 3e).
- [ ] `(AI)` Extend `modules/services/monitoring/security-monitor/` with runtime wire-level checks (closing the gap between Nix eval contracts and live network behavior):
  - Local `sshd -T` PQ KEX/cipher check.
  - `yirukou:443` & `:24120` negotiated TLS 1.3 PQ group + mTLS leaf expiry days metric (alert `< 45d`).
  - `tailscale status --json` count of active mesh peers not using `wg-v1-ts-pqh-v1`.
- [ ] `(AI)` Pass `nix fmt -- --fail-on-change`, `nix build --no-link .#checks.x86_64-linux.{contracts,dr-recovery,ai-gate,docs,docs-links}`, and retire this plan file once every stage is checked off.

## Rollout order

Each stage is an independent, rollback-safe release (never mix router storage/impermanence generations with crypto cutovers):

1. **Stage 1 (SSH transport, SSOT & metadata)** — fixes the active PQ KEX downgrade in `users/assets/dotfiles/ssh/config` and hardens `yichuang` + mesh `sshd` with zero key churn.
1. **Stage 2 (Tailscale `>= 1.106.4`, `cloudflared --post-quantum`, Samba `SMB3_11` + `seal`)** — pure config/version upgrades closing overlay, tunnel, and plaintext LAN exposure.
1. **Stage 3 (SOPS `age1pq1` + secret rotation + Attic `HS256`)** — 5 sub-stages (`3a`→`3e`) avoiding `sops-install-secrets` missing-keyfile failure while closing public Git HNDL exposure.
1. **Stage 4 (SSH `ssh-mldsa44-ed25519` + FIDO2 `-sk` + AI-daemon `.ssh` isolation)** — 5 sub-stages (`4a`→`4e`) with dual host keys before dropping `ssh-ed25519`, closing active PQ auth forgery and local AI key theft.
1. **Stage 5 (TLS 1.3 / `ec384` / loopback `ML-DSA-87` interop proof / mTLS CA cutover / optional ECH)** — 4 sub-stages (`5a`→`5d`), proving cross-runtime PQ cert interop before touching production `/persist/keys/mtls/`.
1. **Stage 7 (Independent pure-eval contracts + `security-monitor` wire probes)** — locks Stages 1–5 against silent regression.
1. **Stage 6 (Authelia WebAuthn + LUKS2 on `yixiaoqing` & `bootstrap-disk.sh`)** — staged around FIDO2 enrollment and a planned laptop disk-reprovision window.

## Open questions

1. **LAN SSH password fallback — resolved 2026-12-04**: Keep the `Match Address 10.42.0.0/24,!10.42.0.1` `PasswordAuthentication yes` and `KbdInteractiveAuthentication yes` exception for non-NixOS LAN devices; global password authentication remains disabled.
1. **`yichuang` (WSL2) `sshd` — resolved 2026-12-04**: Disable `services.openssh`; the listener is unused.
1. **Human SSH key policy (`yi`)**: Are two physical FIDO2 tokens (primary + backup) on hand to enroll `ed25519-sk` (`-O resident -O verify-required`) for SSH + Git + Authelia, or should Stage 4d start with passphrase-encrypted `id_mldsa44_ed25519` (`-a 128`) + AI-daemon `.ssh` isolation?
1. **Tailscale SSH (`yi.tailscale.ssh = true`)**: Once OpenSSH runs PQ KEX + `ssh-mldsa44-ed25519` + `ai-gate` and Tailscale runs `v1.106.4+` (`wg-v1-ts-pqh-v1`), keep Tailscale SSH on `yirukou`/`yifuwuqi`/`yixiaoqing` as a recovery lane or disable it for a single audited SSH policy surface?
1. **Unbound WAN DNS privacy vs autonomy**: Keep direct iterative WAN recursion (zero third-party DNS trust, DNSSEC validated, ISP observes minimized QNAMEs), or forward over PQ-TLS DoT to an upstream resolver?
1. **Edge TLS 1.2 compatibility & ECH**: Does any LAN/tailnet client (TV, Jellyfin, IoT) require TLS 1.2 on `yirukou:443`, or can Stage 5a enforce TLS 1.3-only? Should Stage 5d include Cloudflare-coordinated TLS 1.3 ECH for `*.aset.love`?
1. **SOPS Git history secret rotation scope**: After Stage 3d rekeying, confirm rotating all API/tunnel/VPN/deploy tokens + Attic JWT (`HS256`) while keeping DB-coupled `authelia/storage-encryption-key` and `grafana/secret-key` stable.
