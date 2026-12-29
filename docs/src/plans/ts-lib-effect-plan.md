# Shared TypeScript library (`packages/ts-lib`), Effect 4, and `mk-ts-package`

Status: Phases 7–8 passed the user’s flake check and were switched on `yifuwuqi`. CI bridge, Firecrawl and policy test changes are local. The new policy helper needs Git registration before the final flake check.

## Objective

Eliminate cross-package TypeScript and Nix packaging duplication across the repository by introducing a shared `packages/ts-lib` library backed by the pure layer of Effect 4 (`effect/Result`, `effect/Schema`, `effect/Predicate`, `pipe`), consolidating the ~750+ lines of hand-written JSON/config validators onto `effect/Schema`, and extracting a shared Nix builder (`nix/mk-ts-package.nix`) for all Node 26 native-type-stripped TypeScript packages, ESLint, and tsconfig wiring.

## Current state

All six runtime packages use the shared builder, Effect schemas and shared helpers. SillyTavern keeps the client and managed plugin standalone. Its installed checks use `withWorkdir` from `ts-lib/fs.ts`, keeping `node:test` outside the installed helper. Jellyfin validates nested targets before contacting the server. Digarr normalizes endpoints during decoding. Arr keeps profile, indexer and removal checks alongside the schemas. The shared writer uses complete writes and sets permissions on the open file before rename.

The Phase 7–8 flake check covered the Arr integration suite and the CI bridge baseline. The subsequent CI bridge migration preserves the manifest and ledger versions, atomic writes, flock and the isolated SQLite cache. Firecrawl retains PostgreSQL, socket settings and parser modules. Both now use the shared builder.

All ten compiler projects passed. The 68 files in the runtime manifests cover all local TypeScript imports. Local tests passed for ts-lib (25), Firecrawl offline fixtures (13) and three in-process policy handoff tests. CI bridge passed 25 of 26 tests. The sandbox denied the loopback listener. The policy subprocess test stalled and was stopped. The policy delivery and scenario suites require Home Manager fixtures.

The extraction import used about 96 MiB RSS with the 384 MiB heap cap and 2 GiB address-space limit. This is an import measurement only. Bubblewrap could not create its network namespace in the sandbox. The Nix daemon was inaccessible. The local treefmt wrapper was used for changed files.

### Baseline before consumer migrations

The shared presets live in `packages/ts-lib/tsconfig/`. The independent `eslint-env` package lives in `packages/ts-lib/eslint/` with its own npm lockfile and compiler. The builder excludes this directory from library and consumer sources. The library TypeScript project includes only top-level TypeScript files.

All nine consumer configurations rendered identically before and after relocation with TypeScript 7.0.2. Omitting the Node preset in memory failed configuration loading as expected. Restoring it cleared the error. All ten projects passed no-emit checks. The ESLint config passed with TypeScript 6.0.3 using installed dependencies. ESLint and the ts-lib, Jellyfin, SillyTavern and Digarr suites passed. The sandbox denied loopback listeners in `arr/media-cli.test.ts` and `ci-bridge/build.test.ts`.

At `a1514ec`, the shared library and builder exist. None of the six runtime packages imports the library or uses the builder yet. The existing development links resolved on yitaishi. All installed TypeScript files in `sillytavern-tools` and `jellyfin-reconcile` matched the checkout byte for byte. This comparison does not verify the complete build inputs.

Six runtime TypeScript packages (63 runtime files, 14,473 LOC) plus `packages/ai-policies` tests and `packages/ts-lib/eslint` share almost identical Nix build/check/install derivations and duplicate core primitives:

- **Error/cleanup boundary (`outcome.ts`):** Five full copies (`packages/arr`, `packages/ci-bridge`, `packages/firecrawl-mcp`, `packages/jellyfin`, `packages/sillytavern`), one inline copy (`packages/sillytavern/managed-logit-bias.ts`), and four inline `Promise.allSettled` shims (`packages/digarr/client.ts`, `packages/sillytavern/logit-bias-client.ts`, `modules/services/ai/dsh/auto-continue-max-tokens.mjs`, `packages/zero-parades/src/web/app.js`). Signatures have already drifted (`withCleanup` sync-vs-async `run`, unused `withCleanup` in `arr`/`jellyfin`, `map`/`flatMap`/`parseJson` only in `firecrawl-mcp`, `errorMessage` only in `jellyfin` and inlined 9+ times elsewhere).
- **Type guards:** `isRecord` is duplicated six times (`arr`, `ci-bridge`, `digarr`, `firecrawl-mcp`, `jellyfin`, `sillytavern`); `isNonEmptyString` (2× + inline); `asRecords` (2×).
- **Single-line secret/credential readers:** Five copies (`arr/credentials.ts`, `arr/media-io.ts`, `ci-bridge/common.ts`, `digarr/client.ts`, `jellyfin/guards.ts`) with divergent `key=value`, `EACCES`, and `ENOENT` handling.
- **Strings and ordering:** `stripTrailingSlashes` / `trimTrailingSlash` in four packages (unused in `ci-bridge`); `compareCodeUnit` in two (`ci-bridge`, `firecrawl-mcp`).
- **Atomic file writes (`writeFileAtomic`):** Three copies (`ci-bridge/common.ts` with `0o644` + `fsyncSync`, `sillytavern/json.ts` with `0o700` dir / `0o600` file without `fsyncSync`, `arr/seerr-overlay.ts` with `0o600` without `fsyncSync`).
- **JSON HTTP and readiness polling:** Three copies (`arr/servarr.ts`, `digarr/client.ts`, `jellyfin/client.ts`) repeating `fetch` + `AbortSignal.timeout` + `HTTP status: raw.slice(0, 400)` + empty-body JSON + `performance.now()` poll loops; `arr` and `jellyfin` duplicate `/HTTP 40[13]/` auth-grace logic; `digarr` and `jellyfin` duplicate `MediaBrowser` auth headers.
- **Hand-written JSON/config validation (~750+ LOC):** `arr/targets.ts`, `arr/media-io.ts`, `digarr/merge.ts`, `ci-bridge/common.ts`, `sillytavern/json.ts`, `firecrawl-mcp/firecrawl-api.ts`, while `jellyfin/reconcile.ts` has only minimal validation.
- **JSON merge/formatting, CLI boilerplate, and test support:** `mergePatch` (`jellyfin`) vs `mergeJq` (`sillytavern`), `stringifyJson`, `fail`/`usage` (`sillytavern/cli.ts`, inlined in `arr`), `withWorkdir` (`sillytavern`), `mulberry32`/`shuffle` (`firecrawl-mcp`), plus internal dupes in `firecrawl-mcp` (`readBytes`, `execFile` + stdin kill, `AbortSignal.any` + timeout) and `ci-bridge` (SQLite read-only temp-table setup, exit-code normalization, repeated path literals).
- **Nix packaging and development shell.** Six consumer derivations still repeat source selection, type checks, Node tests and wrapper setup. `nix/devshell.nix` links shared modules into all six consumers, ai-policies and ts-lib.
- **Uninspected boundary:** `packages/ai-policies/*.test.ts` filenames were not opened during read-only planning; Phase 3 inspects and aligns them.

## Decisions

- **Library stack:** `packages/ts-lib` + **Effect 4** (`effect@4.2.2` LTS, pure ESM, 0 runtime dependencies, Node 26 / TS 6 native), using the **pure layer only**: `effect/Result`, `effect/Schema`, `effect/Predicate`, and `pipe`/`flow`. Keep ordinary `async`/`await` plus `ts-lib` async/cleanup/I/O helpers; do not adopt the `Effect` fiber runtime, `Layer` DI, or `Stream` for CLIs.
- **Effect Nix packaging and closure hygiene:** Pin the single zero-dependency `effect` npm tarball in `nix/nvfetcher.toml` (managed by `update-hashes`, matching `node-types` and `undici-types`) and unpack it in `nix/effect.nix` shipping `package.json` and `dist/**/*.{js,d.ts}` while stripping `src/`, `*.map`, `ai-docs/`, `AGENTS.md`, and `CLAUDE.md` first, plus any unused heavy `dist/*` subpath directories (`dist/ui`, `dist/ai`, `dist/cluster`, `dist/sql`, `dist/protobuf`, etc.) verified not statically imported by `effect`'s core barrel once the Phase 3 unpacked tarball is inspected.
- **Public package output:** Expose `packages/<system>/ts-lib` via `nix/packages.nix` (which also automatically provides `checks.<system>.package-ts-lib`).
- **Node 26 type-stripping layout:** Because Node 26 refuses to strip TypeScript inside any `node_modules/` path, `packages/ts-lib/` stays a sibling directory (`../ts-lib/*.ts` in the working tree; symlinked as `$out/lib/ts-lib` beside `$out/lib/<pkg>` in Nix). Compiled `.js` dependencies (`effect`, `@types/node`, `undici-types`) live in a shared `node_modules` tree linked into `packages/ts-lib/node_modules` (and consumer builds/devshell), so consumers carry zero per-package lockfiles or npm hashes.
- **TSConfig strictness:** Added `"erasableSyntaxOnly": true` to `packages/ts-lib/tsconfig/node.json`, verified against nixpkgs TS (`7.0.2`) and `eslint-env`.
- **Error-handling depth:** Boundary-only `Result` + cleanup. Lift throwing JS/Node/Promise APIs into `effect/Result` (`Result.try` eliminates the last `try` block in `outcome.ts` and every `eslint-disable-next-line no-restricted-syntax` in non-standalone packages). Use typed `Result` returns internally only where callers branch on failure (e.g., `Schema.decodeUnknownResult`, `parseJson`, `arr/media-graph.ts` `PlanResult`).
- **Consolidation scope:** Full shared toolkit + unified `effect/Schema` layer in `packages/ts-lib/`:
  - `outcome.ts`: re-exports `effect/Result` as `Result` plus `pipe`/`flow` from `effect/Function`, `fromThrowable` (`Result.try`), `fromPromise`, `fromAsync`, `withCleanup`, `withSyncCleanup`, `errorMessage`, `parseJson`.
  - `guards.ts`: `isRecord`, `isNonEmptyString`, `isNonBlankString`, `isStringArray`, `asRecords`, `ownEntry`, `hasErrorCode`.
  - `schema.ts`: re-exports `effect/Schema` as `Schema` plus `decodeOrThrow`, `decodeResult`, `decodeJson`, `decodeJsonResult`, `decodeJsonFile`, `NonEmptyString`, `NonBlankString`, `Port`, `HttpUrlString`, `RecordUnknown`, `StringRecord` (leveraging `Schema.optionalKey` for `exactOptionalPropertyTypes: true`).
  - `credentials.ts`: unified single-line and optional `key=value` secret readers (`SecretReadOptions`, `stripSingleLineEnding`, `readSecretFile`, `readCredential`, `loadCredentials`, `mustKey`, optional `EACCES` hint).
  - `fs.ts`: `withWorkdir`, `writeFileAtomic(filePath, contents, { mode?, dirMode?, fsync? })` preserving exact durability (`fsyncSync` for `ci-bridge`) and permission (`0o700`/`0o600` for `sillytavern` and `arr/seerr-overlay`) contracts, plus `AtomicWriteOptions`, `readTextIfExists`, `readStreamBytes`.
  - `http.ts`: `FetchJsonOptions`, `PollOutcome`, `HttpError`, `parseRetryAfterMs`, `combineTimeoutSignal`, `fetchJson`, `pollUntil`, `isAuthStatusError`, `mediaBrowserAuthHeader`.
  - `json.ts`: `MergeOptions`, `stringifyJson`, `mergePatch` (prototype-pollution guarded, covering `jellyfin/merge.ts` and `sillytavern/json.ts`), `mergeUnknown`, `fillMissing`, `hasDrift`, `computeRecordPatch`, `canonicalJson`.
  - `strings.ts`: `stripTrailingSlashes(value, minLength = 0)`, `stripLeadingSlashes`, `compareCodeUnit`.
  - `cli.ts`: `fail`, `usage`, `runCli`.
  - `test-support.ts`: `mulberry32`, `shuffle`, `captureLogs` (kept out of runtime `installPhase` closures).
- **Standalone targets:** Keep `packages/sillytavern/logit-bias-client.ts`, `packages/sillytavern/managed-logit-bias.ts`, `modules/services/ai/dsh/auto-continue-max-tokens.mjs`, and `packages/zero-parades/src/web/app.js` self-contained with no bundler added.
- **Shared Nix builder (`nix/mk-ts-package.nix` + `nix/ts-modules.nix`):** Deduplicate the TypeScript package derivations and centralize `../ts-lib/tsconfig`, `../ts-lib`, shared `node_modules` (`node-types` + pruned `effect`), `chmod u+w ..` before linking `../node_modules` when `includeTsLib` is true, `tsc -p tsconfig.json`, `node --test`, `nodejs_26` `makeWrapper`, and `installCheckPhase` exit-2 checks—with extension hooks for package-specific needs (`firecrawl-mcp` PostgreSQL check + `parserModules` + `bwrap` env vars; `sillytavern` client/plugin builds and `.check.ts`; `ci-bridge` `util-linux` + `--disable-warning=ExperimentalWarning`). Added `"erasableSyntaxOnly": true` in `packages/ts-lib/tsconfig/node.json` and wired `nix/devshell.nix` for all TS packages including `ts-lib`, `digarr`, and `jellyfin`.

### Hosts, compatibility, and acceptance checks

- **Affected hosts and surfaces:** `yifuwuqi` (runs `arr`, `ci-bridge`, `digarr-reconcile`, `firecrawl-mcp`, `jellyfin`, `sillytavern`), `yitaishi` / developer shells (`devShells.default`, `eslint-env`), and all Home Manager profiles (`checks.ai-policies`). No NixOS module options, systemd unit contracts, CLI flags, exit codes, file permission modes, or on-disk/HTTP wire formats change.
- **Equivalence and verification gates:**
  - Before migrating any package, confirm the existing package tests and `nix build --no-link` baseline are green.
  - Each `ts-lib` module ships deterministic unit + seeded property tests (`effect/Schema` decode/error & `exactOptionalPropertyTypes` contracts, `outcome` functor/monad + async cleanup laws, `mergePatch` right-identity/idempotence/frame/prototype-guard laws, `writeFileAtomic` permission/cleanup tests, `credentials` CRLF/`key=value` tests, `http`/`pollUntil` auth-grace tests).
  - Acceptance gates (executed by the user under the no-Nix-except-`fmt` rule):
    - `nix fmt -- --no-cache --fail-on-change` (Prettier + ESLint with `TryStatement` ban, zero `no-restricted-syntax` suppressions outside `managed-logit-bias.ts`).
    - `nix build --no-link -L` on `.#ts-lib` (or check), `.#arr`, `.#ci-bridge`, `.#digarr-reconcile`, `.#eslint-env`, `.#firecrawl-mcp`, `.#jellyfin`, `.#sillytavern`, `.#checks.x86_64-linux.ai-policies`, `.#checks.x86_64-linux.dsh-auto-continue`, `.#checks.x86_64-linux.sillytavern-settings-overlay`, `.#checks.x86_64-linux.sillytavern-theme-font`, `.#checks.x86_64-linux.treefmt`, and `.#checks.x86_64-linux.nix-unit-tests`.
    - Inspect pruned `effect` store closure size (`du -sh` / `nix path-info -Sh`) and verify `firecrawl-mcp/extract.ts` remains well within its `bwrap` `--max-old-space-size=384` budget.

## Phases

- [x] (User) Review and approve this plan (including whether `effect` should be pinned via `nix/nvfetcher.toml` and whether `packages/ts-lib` should also expose a `.#ts-lib` package/check output).
- [x] (AI) Add `effect` tarball entry to `nix/nvfetcher.toml` and create the initial pruned `nix/effect.nix` derivation (deferring `node-types` / `packages.nix` wiring until `generated.effect` exists).
- [x] (User) Run `update-hashes effect` (or `nvfetcher` for `effect`) to populate `nix/sources/generated.{nix,json}` and confirm `nix build --no-link` of the pruned `effect` derivation and its unpacked size.
- [x] (AI) Inspect the Phase 3 unpacked `effect` store output for static imports and strip verified unused heavy `dist/*` subpaths in `nix/effect.nix`, then create `packages/ts-lib/` (`package.json`, `tsconfig.json`, `outcome.ts`, `guards.ts`, `schema.ts`, `credentials.ts`, `fs.ts`, `http.ts`, `json.ts`, `strings.ts`, `cli.ts`, `test-support.ts`, and `*.test.ts` unit + seeded property suites) and verify with `nix fmt` and `node --test` (`18M` pruned `effect`; fixed `RequestInit["headers"]` in `http.test.ts`).
- [x] (AI) Create `nix/mk-ts-package.nix` and wire `ts-lib`, `eslint`/tsconfig (`erasableSyntaxOnly` check in `packages/ts-lib/tsconfig/node.json`), `nix/packages.nix`, and `nix/devshell.nix` (adding `ts-lib`, `digarr`, `jellyfin`).
- [x] (User) Run `nix build --no-link -L .#ts-lib .#eslint-env .#checks.x86_64-linux.nix-unit-tests` to verify `ts-lib` typechecks, passes all tests, and builds cleanly under Nix (`/nix/store/zp3sby94j5rx3fam0c3ldvd8kgy44m4g-ts-lib-0.1.0`, `effect` pruned to `18M`).
- [x] (AI) Phase 6.5. Move ESLint and shared presets under ts-lib, update all consumers, hash management and documentation, and check compiler settings and tooling isolation locally.
- [x] (User) Register all eight moved files and verify the pre-migration package builds through `nix flake check`. Commit `d373f67` includes all eight moves. The flake exposes each TypeScript package as a build check.
- [x] (AI) Phase 7 baseline at `a1514ec`. TypeScript no-emit and Node 26 tests passed for ts-lib (7 files), SillyTavern (6 files) and Jellyfin (4 files).
- [x] (AI) Migrate `packages/sillytavern` and `packages/jellyfin` to `packages/ts-lib` + `effect/Schema` + `mk-ts-package.nix`, removing their duplicated `outcome.ts`, `guards.ts`, `json.ts` primitives, `cli.ts`, `test-support.ts`, and client/poll/credential boilerplate (keeping `logit-bias-client.ts` and `managed-logit-bias.ts` standalone).
- [x] (AI) Migrate `packages/digarr` and `packages/arr` to `packages/ts-lib` + `effect/Schema` + `mk-ts-package.nix`, replacing hand-written parsers (`arr/targets.ts`, `arr/media-io.ts`, `digarr/merge.ts`), `credentials.ts`, `guards.ts`, `outcome.ts`, `servarr.ts`/`client.ts` HTTP+poll boilerplate, and `seerr-overlay.ts` atomic write.
- [x] (User) Verify the four Phase 7–8 migrations and CI bridge baseline with `nix flake check`. Switched `yifuwuqi`.
- [x] (AI) Migrate `packages/ci-bridge` to `packages/ts-lib` + `effect/Schema` + `mk-ts-package.nix`, removing `outcome.ts` and shared `common.ts` duplicates (`isRecord`, `compareCodeUnit`, unused `trimTrailingSlash`, `readSecretFile`, `writeFileAtomic`, manifest/ledger validators) and deduplicating internal SQLite temp-table setup, exit-code normalization, and repeated default paths.
- [x] (AI) Migrate `packages/firecrawl-mcp` to `packages/ts-lib` + `effect/Schema` + `mk-ts-package.nix`, removing `outcome.ts`, `guards.ts`, `HttpError`/`retryAfter`/`compareCodeUnit`/`mulberry32`/`shuffle` duplicates, and deduplicating internal `readBytes`, `execFileWithStdin`, `combineTimeout`, and repeated limit/advisory-lock constants.
- [ ] (AI) Verify the installed extraction worker under Bubblewrap with representative inputs on a host that allows user namespaces.
- [x] (AI) Audit the policy check and tests. Share policy fixture readers in `packages/ai-policies/test-support.ts` and keep the standalone handoff independent. The shared tsconfig is already wired. Only `managed-logit-bias.ts` retains a `try` block in JS/TS sources.
- [ ] (User) Register the new helper with `git add -N -- packages/ai-policies/test-support.ts` if still untracked. Run `nix fmt -- --no-cache --fail-on-change` and `nix flake check` to verify these changes with the generated fixtures and disposable PostgreSQL cluster.
- [ ] (User) Run the full Nix build and check gate across all TypeScript packages, SillyTavern checks, `ai-policies`, `dsh-auto-continue`, `nix-unit-tests`, and `treefmt`, plus closure-size inspection; review the diff and own staging, commit, and deployment.

## Rollout order

1. Pin and build the pruned `effect` derivation first (zero behavior change on existing packages).
1. Land and test `packages/ts-lib` + `nix/mk-ts-package.nix` in isolation with its own unit and property suite before touching consumers.
1. Migrate consumers from lowest operational risk to highest: `sillytavern` + `jellyfin` -> `digarr` + `arr` -> `ci-bridge` -> `firecrawl-mcp` -> `ai-policies`.
1. Run full `nix fmt` + `nix build --no-link -L` verification across all packages and checks before any host rebuild. On regression in any consumer, revert only that consumer's migration while keeping `ts-lib` intact.

## Open questions

None — all open questions resolved (`yes` to stripping verified unused heavy `dist/*` subpaths in `nix/effect.nix`, exposing `packages/<system>.ts-lib`, and adding `"erasableSyntaxOnly": true` once compatibility is verified).
