# CI/CD Quality & Static Analysis Expansion

## Status: IN PROGRESS — Phase 5

## Objective

Expand static analysis, test coverage, and workflow/supply-chain gating across Nix, JS/TS, Python, CSS, and YAML using tools in `nixpkgs` and `treefmt-nix`, integrated into local `nix fmt`, sandboxed `nix flake check`, package builds, and push-triggered Forgejo CI (no PR workflows or heavyweight web servers).

## Current State

- Formatting and linting in `nix/treefmt.nix` runs `deadnix`, `nixf-diagnose`, `statix`, `nixfmt`, `shfmt`, `shellcheck`, `shellharden`, `ruff-check` (`S`, `B`, `C90`, `SIM`, `UP`), `ruff-format`, `actionlint`, `yamlfmt`, `yamllint`, `zizmor`, `jsonfmt`, `taplo`, `mdformat`, `typstyle`, `prettier`, and `eslint`.
- ESLint lives in `packages/eslint` (`eslint.config.ts`, `eslint-plugin-sonarjs`). `*.mjs` is in the prettier and eslint includes, and `checks.dsh-auto-continue` runs the max-token test.
- `packages/zero-parades` and `packages/seenix` run `ty check` against their own Python closures. `checks.stylelint` covers `packages/zero-parades/src/web/style.css`.
- `checks.ast-grep` scans `*.nix` for `rec`, top-level `with`, nested `with`, `<nixpkgs>`, and `writeShellScript*`. Audited `writeShellScript*` callers stay on the rule ignore list.
- `checks.nix-unit-tests` covers `modules/addresses.nix`, `modules/virtualisation/container-identity.nix`, and `modules/services/ai/models.nix`.
- `.forgejo/workflows/ci.yml` has no `pull_request:` trigger. `.forgejo/workflows/cd.yml` passes `${{ }}` values through `env:`. The `audit` job runs `flake-checker` and `trivy fs` with its cache under `$STATE_BASE/trivy-cache`. `pkgs.flake-checker` and `pkgs.trivy` are on the Forgejo runner `hostPackages`, which takes effect only after `yifuwuqi` is activated.

## Decisions

1. **Reuse `pkgs.trivy` (`trivy fs`) instead of adding `osv-scanner`**: `yifuwuqi` already uses `trivy` in `modules/services/monitoring/security-monitor/scripts/cve-scan.sh`; run `trivy fs` in a Forgejo CI job with a runner-owned cache directory under `$STATE_BASE/trivy-cache` so `nix-builder` never collides with root's `/var/cache/trivy`.
1. **Run `pkgs.flake-checker` in Forgejo CI rather than inside a Nix build sandbox**: Nix build sandboxes clamp the clock to epoch `1970`, which breaks `numDaysOld` checks; running `flake-checker` in `.forgejo/workflows/ci.yml` evaluates real `flake.lock` staleness and branch support.
1. **Run `pkgs.ty` per Python runtime closure**: `packages/zero-parades` imports custom-packaged `UnityPy` and `fsb5`, so `ty check` runs inside `packages/zero-parades/default.nix` (`checkPhase` with `pythonEnv`) and `packages/seenix/default.nix` (`checkPhase` with `python3`) to avoid false `unresolved-import` errors.
1. **Keep pure Nix unit tests sandbox-compatible**: use `lib.debug.runTests` inside `nix/checks.nix` rather than invoking `nix` inside a sandbox via `nix-unit`.
1. **Avoid YAML formatter/linter conflicts**: configure `programs.yamllint` in `nix/treefmt.nix` compatibly with `yamlfmt` and `prettier` (keep `key-duplicates` and `truthy`; disable `document-start` and restrictive `line-length`).
1. **No PR-only tooling**: remove `pull_request:` from `.forgejo/workflows/ci.yml` and omit PR comment bots.

## Phases

### Phase 1: JS/TS, `.mjs` Coverage, SonarJS, and Existing Test Wiring

- [x] `(AI)` Update `nix/treefmt.nix` so `prettier` and `eslint` include `*.mjs`, and format/lint `modules/services/dsh/auto-continue-max-tokens.mjs` and `modules/services/dsh/auto-continue-max-tokens.test.mjs`.
- [x] `(AI)` Add `eslint-plugin-sonarjs` to `packages/eslint/package.json`, regenerate `packages/eslint/package-lock.json`, update `npmDeps.hash` in `packages/eslint/default.nix`, enable `sonarjs.configs.recommended` in `packages/eslint/eslint.config.ts`, and resolve high-signal findings in `packages/arr`, `packages/firecrawl-mcp`, `packages/zero-parades/src/web/app.js`, and `modules/services/dsh/*.mjs`.
- [x] `(AI)` Wire `node --test` on `modules/services/dsh/auto-continue-max-tokens.test.mjs` into `nix/checks.nix` (`dsh-auto-continue`), verifying `nix build .#package-eslint-env .#checks.x86_64-linux.dsh-auto-continue` and `nix fmt -- --fail-on-change` pass.

### Phase 2: Python (`ruff` Rules + `ty`) and CSS (`stylelint`)

- [x] `(AI)` Enable `S` (bandit), `B` (bugbear), `C90` (mccabe complexity), `SIM`, and `UP` on `programs.ruff-check` in `nix/treefmt.nix` (and `ruff.toml` if per-rule tuning is needed), fixing or annotating findings in `packages/zero-parades/src/{extract_dialogue,player_server}.py` and `packages/seenix/serve.py` (including guarded `int()` query parsing on `/api/lines`).
- [x] `(AI)` Add `pkgs.ty` type checks inside `checkPhase` of `packages/zero-parades/default.nix` (against `pythonEnv`) and `packages/seenix/default.nix` (against `python3`), adding type annotations where required.
- [x] `(AI)` Add a `stylelint` check in `nix/checks.nix` (or `packages/zero-parades/default.nix`) using `pkgs.stylelint` with explicit built-in rules covering `packages/zero-parades/src/web/style.css`, verifying `nix build .#package-zero-parades .#package-seenix` and `nix fmt -- --fail-on-change` pass.

### Phase 3: Nix Structural Rules (`ast-grep`) and Pure-Eval Unit Tests

- [x] `(AI)` Add an `ast-grep` ruleset (`nix/ast-grep/sgconfig.yml` and rules) scanning `*.nix` for `rec { ... }`, top-level `with`, nested `with`, `pkgs.writeShellScript*`, and `<nixpkgs>` lookup paths, wired as `checks.ast-grep` in `nix/checks.nix`.
- [x] `(AI)` Fix existing repo violations surfaced by `ast-grep`: remove top-level `with pkgs;` in `modules/desktop/gnome/extensions.nix`, replace `rec {` in `secrets/keys.nix`, `modules/maintenance.nix`, and `modules/theme-assets.nix`, and migrate or explicitly exclude audited `writeShellScript*` callers.
- [x] `(AI)` Add `checks.nix-unit-tests` in `nix/checks.nix` using `lib.debug.runTests` over pure helpers in `modules/virtualisation/container-identity.nix`, `modules/addresses.nix`, and `modules/services/ai/models.nix`, verifying `ast-grep`, `nix-unit-tests`, `contracts`, and NixOS host evals (`yifuwuqi`, `yirukou`, `yitaishi`, `yixiaoqing`) pass.

### Phase 4: Workflows (`zizmor`, `yamllint`), `flake-checker`, and `trivy fs` CI Gates

- [x] `(AI)` Enable `programs.yamllint` (aligned with `yamlfmt`) and `programs.zizmor` (with `includes` overridden to `.forgejo/workflows/*.yml` and `.forgejo/workflows/*.yaml`) in `nix/treefmt.nix`.
- [x] `(AI)` Remove the unused `pull_request:` trigger from `.forgejo/workflows/ci.yml` and refactor `.forgejo/workflows/cd.yml` so `${{ ... }}` values pass via `env:` instead of direct interpolation into `run:`, clearing all `zizmor` findings.
- [x] `(AI)` Add a lightweight `audit` job in `.forgejo/workflows/ci.yml` running `flake-checker` on `flake.lock` and `trivy fs --scanners vuln --exit-code 1 --severity CRITICAL,HIGH` on repo lockfiles (DB cached under `$STATE_BASE/trivy-cache`), adding `pkgs.flake-checker` and `pkgs.trivy` to `modules/services/forgejo-runner.nix` `hostPackages` if not resolved via `nix`, then verifying `nix flake check --no-build`, `checks.treefmt`, `checks.docs`, `checks.docs-links`, and `yifuwuqi` toplevel eval pass.

### Phase 5: Rollout & Verification

- [ ] `(User)` Activate `yifuwuqi` (if `modules/services/forgejo-runner.nix` changed) and push `develop` to trigger the updated Forgejo CI pipeline.
- [ ] `(AI)` Verify all Forgejo CI jobs (`eval`, `build`, `audit`, `finalize`) pass green and retire this plan file (`docs/src/plans/ci-cd-quality-plan.md`).

## Rollout Order

1. Phase 1 (`eslint-plugin-sonarjs`, `.mjs` coverage, `dsh-auto-continue` test).
1. Phase 2 (`ruff` rules, `ty` typecheck, `stylelint`).
1. Phase 3 (`ast-grep` rules + cleanup, `nix-unit-tests`).
1. Phase 4 (`yamllint`, `zizmor`, workflow hardening, `flake-checker` + `trivy fs`).
1. Phase 5 (User activation/push and Forgejo CI verification).

## Open Questions

None.
