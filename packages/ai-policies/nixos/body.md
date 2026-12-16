# Nix and NixOS Skill

Apply these domain rules whenever authoring, refactoring, or reviewing Nix expressions, NixOS/Home Manager modules, packages, overlays, or flakes.

## 1. Host and mesh context

- Identify the workspace host once when unknown (`hostname` if shell use is allowed). Do not infer a host from a checkout path or treat a sandbox as a deployed host.
- Host configurations live under `hosts/<hostname>/configuration.nix`. Ensure evaluations, builds, and service inspections target the intended host; when editing a different host's configuration, state the target host explicitly.
- For cross-host read-only inspection (systemd units, journals, runtime state), invoke `ai-ssh <host> <command>` directly without running a local `hostname` check first.

## 2. Local inputs first (`/etc/nix/inputs`), authoritative fallback second

- Inspect local sources first. `/etc/nix/inputs` describes the activated system, not necessarily the checkout's `flake.lock`. Compare the relevant input's resolved store path or locked hash. If absent or different, use the matching locked source from the store or an authorized flake evaluation. Report gaps; do not substitute another version or change the lock to investigate.
- Interpret `/etc/nix/inputs` examples in the references relative to the matching tree. Before writing helpers, schemas or external formatters, check `nixpkgs/lib/default.nix` and relevant siblings (`attrsets`, `lists`, `strings`, `modules`, `options`, `generators`, `cli`, `fileset`), `pkgs/pkgs-lib/formats.nix`, `pkgs/build-support/trivial-builders/default.nix` and sibling modules.
- Never guess option names, option types, module internals, or builder arguments; verify them in source.
- If local evidence is insufficient, follow the shared web research rules for primary upstream sources: [nix.dev](https://nix.dev/guides/best-practices), [NixOS modules](https://nixos.org/manual/nixos/stable/#sec-writing-modules), [Nixpkgs conventions](https://nixos.org/manual/nixpkgs/stable/#chap-conventions), RFCs 42/45/140/145/166 and [flake.parts](https://flake.parts/module-arguments.html). Distinguish upstream guidance from locked behavior.

## 3. Functional combinators and `code-quality` in Nix

- **Attribute sets:** Stay in the `AttrSet` monoid with native `lib` helpers (`lib.concatMapAttrs`, `lib.genAttrs`, `lib.mapAttrs'`, `lib.mapAttrsRecursive`, `lib.mergeAttrsList`, `lib.attrByPath`, `lib.findFirst`, `lib.pipe`). Chaining `listToAttrs`, `concatMap`, and `mapAttrsToList` through intermediate `{ name = ...; value = ...; }` pairs—or building intermediate wrapper attrsets only to unpack them one line later—is representation bouncing.
- **Products and lists:** Combine independent domains (`A × B`) applicatively with `lib.cartesianProduct` instead of nested list mappings; prefer `lib.concatMap` over `concatLists (map ...)`.
- **Nix calibration for `code-quality`:**
  - Nested attribute paths (`services.foo.settings.bar = ...`) are structural data, not control-flow nesting. Module conditionals must use lazy `lib.mkIf` and `lib.mkMerge` rather than strict `if/else` on `config`.
  - `let cfg = config.services.<name>; in` is idiomatic when `cfg` has 2+ consumers; inline single-use `let` bindings, and use `stdenv.mkDerivation (finalAttrs: ...)` instead of single-use `pname`/`version` bindings.
  - `packages/<name>/default.nix`, `hosts/<host>/` and `packages/ai-policies/<name>/body.md` are convention entry points.

## 4. Core Nix invariants

- **Scoping:** Never introduce `rec { ... }` (use `let ... in` or `finalAttrs:`). Never place `with` at file/module top level or chain/nest `with` scopes; prefer `inherit (pkgs) ...;` or explicit `pkgs.<name>`.
- **Purity and store copies:** Never use `<nixpkgs>` lookup paths or unquoted URLs (RFC 45). Never interpolate local paths into strings (`"${./dir}"`, `import "${./file}"`, or `lib.escapeShellArg ./path`) unless copying that path into `/nix/store` at evaluation time is intended; use literal paths for `import`, `dir + "/subpath"` or `toString ./path` for path strings, and `lib.fileset.toSource` (or `dontUnpack = true`) for local package sources.
- **Store secret hygiene:** Anything interpolated into a Nix string or read via `builtins.readFile` lands world-readable (`0444`) in `/nix/store`. Bind `config.sops.secrets.<name>.path` at runtime via systemd `LoadCredential` / `EnvironmentFile` or service-native file directives.
- **Module laziness and merging:** Keep `imports` static (never conditioned on `config`), never combine `lib.mkIf` blocks with shallow `//` (use `lib.mkMerge`), and avoid Import From Derivation (IFD).
- **Executables and shell-in-Nix:** Prefer `lib.getExe` / `lib.getExe'` over `"${pkg}/bin/..."`, and prefer `pkgs.writeShellApplication` (or standalone `.sh` files checked by `treefmt`) over `pkgs.writeShellScriptBin` or unchecked inline bash heredocs.
- **Proportionate verification:** Scale the eval to the edit. A small local change (one file, one option, one host) is verified with `nix eval .#nixosConfigurations.<host>.config.system.build.toplevel.drvPath` plus formatting and lint on the touched files (`nix fmt -- --fail-on-change` or `treefmt --fail-on-change`, `deadnix`, `nixf-diagnose`, `statix check`, `nixfmt --check`); a build only if the change alters a derivation's content. Reserve `nix flake check --no-build` for large or cross-cutting changes — a `flake.nix`/`flake.lock` edit, a new module or host, a `nix/checks/` contract change, or several hosts' module graphs at once — because it re-evaluates every output for little extra signal on a narrow edit.
- **Activation:** Use `nix build --no-link` for build evidence when permitted. Leave rebuilds, activation and remote deployments to the user.

## 5. Route the task

- **Author or refactor NixOS, Home Manager, or `flake-parts` modules:** read [references/module-patterns.md](references/module-patterns.md).
- **Author or update packages, overlays, or embedded shell scripts:** read [references/packaging-and-shell.md](references/packaging-and-shell.md).
- **Review Nix diffs, audit anti-patterns, or verify changes:** read [references/review-checklist.md](references/review-checklist.md).
