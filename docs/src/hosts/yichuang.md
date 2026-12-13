# Host Profile: yichuang (WSL2 Development Node)

`yichuang` provides a native NixOS development environment running inside Windows Subsystem for Linux 2 (WSL2) on the primary Windows workstation.

______________________________________________________________________

## 1. System & Architecture Specifications

| Component                  | Specification                                                      |
| -------------------------- | ------------------------------------------------------------------ |
| **Role**                   | Windows-hosted Linux Development Environment, GPU Compute Client   |
| **Architecture**           | `x86_64-linux` (WSL2 Hypervisor)                                   |
| **WSL Integration**        | `nixos-wsl` flake module (`inputs.nixos-wsl.nixosModules.default`) |
| **Compute / Acceleration** | AMD ROCm support enabled (`rocmSupport = true`)                    |
| **Default User**           | `yi` (with Home Manager profile `yijia`)                           |
| **Secrets Integration**    | Sops-nix with PQ age identity (`/persist/keys/sops/age-pq.key`)    |

______________________________________________________________________

## 2. Environment Configuration

### 2.1 NixOS-WSL Configuration

Configured in `hosts/yichuang/configuration.nix`:

- `wsl.enable = true`: Integrates with the Windows host, interop with Windows binaries, and environment variable synchronization.
- `wsl.defaultUser = "yi"`: Boots directly into the unprivileged developer shell.
- `wsl.startMenuLaunchers = true`: Generates Windows start menu shortcuts for installed GUI and CLI applications.
- Dev tooling is not installed system-wide on any host; enter `nix develop` in the repo for the full suite (compilers, linters, formatters, `gh`, `kubectl`, `dev-certs`).

### 2.2 Remote Access & File Sharing

- **OpenSSH Server**: Disabled (`services.openssh.enable = false`); WSL2 sessions attach directly from Windows.
- **NFSv4.2 Client**: Mounts `/mnt/nfs/share` and `/mnt/nfs/the.files` from `yifuwuqi` (`100.69.0.6`) over Tailscale (requires WSL2 kernel 6.6+ and Windows Tailscale).
- **Attic Cache Client**: Pre-configured to pull cached binary closures from `attic.aset.love/yi`.

______________________________________________________________________

## 3. CI Matrix Build Target

`yichuang` is included in the `.forgejo/workflows/ci.yml` build matrix, ensuring that the WSL2 system closure is continuously evaluated, built, and pushed to the Attic binary cache on every commit.

______________________________________________________________________

## 4. Key Source Files

- `hosts/yichuang/configuration.nix`
- `users/home/yijia.nix`
