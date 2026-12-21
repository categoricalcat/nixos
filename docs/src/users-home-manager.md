# Users and Home Manager

`users/` is the source of truth for accounts, Home Manager profiles, session
programs, assets, and helper scripts.

## Accounts

`users/accounts/default.nix` declares `yi`, `root`, `nix-builder`, `ai`, and optional
`workd` / `github-runner` / `none`. Desktop groups attach only when
`host.desktopEnvironment` is set.

## Home Manager profiles

| Profile            | File                   | Role                                               |
| ------------------ | ---------------------- | -------------------------------------------------- |
| `yi`               | `users/home/yijia.nix` | Interactive user on hosts that import Home Manager |
| `root`             | `users/home/root.nix`  | Reduced admin profile, not a `yi` clone            |
| `workd`            | `users/home/workd.nix` | Isolated work user when `host.workd` is true       |
| standalone `yijia` | `users/home/yijia.nix` | Darwin/homeConfigurations entry in `nix/hosts.nix` |

`modules/home-manager.nix` wires those profiles. Keyboard and monitors come
from `osConfig.desktop` when the NixOS host declares them.

## Session programs

`users/programs/` holds compositor, shell, editor, and desktop-app modules.
Inactive compositor stacks stay imported and gated so their packages do not
enter a host derivation.

## Assets and scripts

- `users/assets/` — dotfiles consumed by Home Manager and ssh
- `users/scripts/` — `ai-ssh` and `nix-sanity`
