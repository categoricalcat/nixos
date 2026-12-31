# Fanatec driver updates

Status: Version label implemented. The pinned commit matched upstream master when checked. Host evaluation and driver build passed. User review and the live wheel check are pending.

## Objective

Keep the Fanatec driver on the latest upstream `master` commit at update time and make the package version identify the pinned source.

## Current state

- [`nix/nvfetcher.toml`](../../../nix/nvfetcher.toml#L30) registers `hid-fanatecff` on upstream `master`. The [generated entry](../../../nix/sources/generated.nix#L150) records commit `ada1c07d91e15c8311419eb1b834feb13304c6f5`, its fixed-output hash and its date. The generated `version` is the commit SHA.
- The [Fanatec module](../../../modules/hardware/fanatec/default.nix#L13) takes its source, date and version label from that entry. [`yitaishi`](../../../hosts/yitaishi/gaming.nix#L20) enables the module.

## Decisions

- Keep tracking `master` through `update-hashes` and label the package `unstable-<date>-<short revision>` from the generated pin. For the checked-in pin, that is `unstable-2026-12-30-ada1c07`. The date and revision will move with the source.

## Phases

- [x] (AI) Review the working tree and derive the label from the generated pin. A focused Nix evaluation matched the label, revision and hash to the generated JSON.
- [x] (AI) Check whether the pin needs a refresh. `update-hashes hid-fanatecff` failed when nvfetcher tried to resolve `ghcr.io` for an unrelated source. [GitHub’s master endpoint](https://api.github.com/repos/gotzl/hid-fanatecff/commits/master) returned the pinned commit, so no pin change was required.
- [x] (AI) Run `nixfmt --check`, `deadnix`, `nixf-diagnose`, `statix check` and `git diff --check`. All passed.
- [x] (AI) Evaluate `yitaishi` and build Fanatec against its selected kernel. The module built for Linux 7.4.0, and the installed `71-fanatec.rules` uses store paths for `bash` and `evdev-joystick`.
- [ ] (User) Review the resulting diff and build evidence before staging or committing. Any activation and live wheel check on `yitaishi` are user steps.

## Rollout order

Check the pin and bind the label to it, then evaluate and build for `yitaishi`. Review the result before any activation. From the repo root, run:

```bash
nix eval .#nixosConfigurations.yitaishi.config.system.build.toplevel.drvPath
nix build --no-link --no-write-lock-file --option builders '' --impure --expr 'let cfg = (builtins.getFlake ("git+file://" + toString ./.)).nixosConfigurations.yitaishi.config; in builtins.head (builtins.filter (pkg: (pkg.pname or "") == "hid-fanatecff") cfg.boot.extraModulePackages)'
```

## Open questions

- None.
