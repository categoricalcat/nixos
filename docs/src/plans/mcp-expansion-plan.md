# Firecrawl MCP expansion

Status: Partial. The user reported a passing flake check and switched `yifuwuqi` before the Firecrawl shared-library migration. The migrated worker needs a fresh package check. Live peer mapping and proxy session isolation remain unverified. Keep segment retrieval disabled and bridge requests synchronous.

## Objective

Expand discovery and extraction through the existing search, scrape and map tools. Support bounded concurrent requests and optional polling. Move the MCP result cache from SQLite to PostgreSQL and coordinate all upstream workers through PostgreSQL.

## Current state

Before this migration, the installed MCP 1.7.0 TypeScript files on yitaishi matched the checkout byte for byte. Node 26 runs the sources. `default.nix` uses `importNpmLock.buildNodeModules` with `package-lock.json` for fflate, saxes and xmlchars. Its check phase starts a disposable PostgreSQL 18 cluster.

The earlier flake check covered `package-firecrawl-mcp` through `nix/packages.nix`. Its package check runs `*.test.ts` against a disposable PostgreSQL 18 cluster. The earlier standalone Node run lacked that cluster. Never point these tests at the deployed database.

The new shared builder preserves the PostgreSQL test cluster and parser dependencies. It adds installed JSON-RPC ping and extraction import checks. The local source worker answered ping and passed 13 offline tests. The package check must verify the installed wrapper and database-backed behavior after migration.

The previously packaged stdio worker accepted 2024-11-05, 2025-03-26 and 2025-06-18 and returned 2025-06-18 for an unknown version. Source inspection shows cancellation by request ID, disconnect on stdin close, a 30-second admission wait and a 180-second flight timeout. These are server limits. The client deadlines, actual bridge lifecycle, live SearXNG configuration and original PDF failure still need observation.

A direct `jobs.ts` smoke test with a deferred result gave 50 unique IDs for one execution. Cancelling one left 49 successful results. Late cancellation preserved success. A second process could not poll the ID, and disconnect cleared it. This does not establish isolation between two clients sharing one proxy process.

`users/home/mcp.nix` starts local stdio workers on yifuwuqi. The yitaishi client connects to the bridge in `modules/services/ai/firecrawl.nix`. Its DynamicUser requests the `firecrawl-mcp` PostgreSQL login. Cache entries are scoped by login. Check actual proxy process reuse and client timeouts before relying on session affinity.

`packages/firecrawl-mcp/postgres.ts` supplies transactions for the result cache and scheduler. Search defaults to one hour, scrape and map to 24 hours. The package uses a cold cache cutover and leaves SQLite files untouched. The current client sets the database owner role after peer login. Review privilege separation, query overhead, logging and peer mapping on the deployed service.

`packages/firecrawl-mcp/README.md` records the tool contract, configurable limits and capability gaps. The optional binary path requires an approved Unix socket provider and a local model for speech. Neither is configured. The unrun `benchmark.ts` simulates 1, 10 and 50 callers in one process. Cold and warm runs mix tools. Fault runs use search only. The package check matches `*.test.ts` and excludes this benchmark. Tests live in the test file of the module they exercise; `expansion.test.ts` is gone.

### Review findings at `a1514ec`

- **Cache hits can enter the queue.** Fixed and covered by the package check. `search.ts` validates against a fresh listing only and reads the cache before refreshing an expired listing, preserving live config reload on misses, covered by `search.test.ts`.
- **Database waiting can outlive a request.** Fixed and covered by the package check. `postgres.ts` bounds queue wait plus execution at 10 seconds, threads request `AbortSignal` from `cache.ts` and `execution.ts`, cleans up aborted permit inserts, and preserves serial handoff on cancellation, covered by the cancelled-behind-`pg_sleep` case in `postgres.test.ts`.
- **Polling depends on worker identity.** `jobs.ts` uses a process-wide map and five-minute terminal retention. `firecrawl-mcp.ts` advertises jobs unconditionally. The research prompt already describes conditional use. Check that two bridge clients cannot access each other's jobs and that repeated polls reach the submitting worker.
- **Extraction limits can drift.** Fixed and covered by `binary.test.ts` in the package check. `limits.ts` shares document/media input and parser output budgets across `binary.ts`, `extract.ts`, and `mime.ts`, and `binary.ts` exports pure `sandboxArguments` covered by `binary.test.ts`.

## Decisions

- Use the socket-only host PostgreSQL service on yifuwuqi. Register a dedicated database and matching owner through `modules/addresses/hosts.nix` and `modules/services/postgresql.nix`. Keep Firecrawl's private NUQ database independent. No database listener or credentials on yitaishi.
- Use separate tables and failure policies. Cache errors permit live retrieval only after admission succeeds. Coordinator errors deny new upstream work. Keep job payloads private to a session unless authenticated cross-worker access is proven necessary.
- Prefer a cold cache cutover. Retain old SQLite files untouched for rollback. Do not pool private client caches or copy historical URLs and content by default. Preserve cache namespaces, canonical keys, byte limits, freshness, partial-result exclusions and explicit refresh. Use generation numbers to prevent late writes from replacing newer results.
- Keep synchronous calls as the default. Use flat opt-in controls only with verified client support. Treat MIME hints as preferences. Keep direct retrieval disabled until egress and parser isolation pass independent checks.

## Phases

- [x] (User) Authorize continued implementation including PostgreSQL migration.
- [x] (AI) Write PostgreSQL cache and permit transactions, package wiring and disposable cluster setup.
- [x] (AI) Add MIME preference ranking, typed conversion handling, process-local polling and offline extraction adapters.
- [x] (AI) Add fixtures, controlled load harness, tool usage and migration documentation.
- [x] (AI) Wire the locked parser dependencies, native processor paths and PostgreSQL 18 test cluster into the Nix package.
- [x] (AI) Review the staged MCP changes and record outstanding findings without changing implementation files.
- [x] (AI) Resolve the cache, deadline and extraction findings above and add regression cases.
- [x] (AI) Check installed stdio negotiation and direct process-local job behavior with synthetic work.
- [ ] (AI) Integrate an approved resource provider, bind continuation to a source version, enforce decoded resource budgets and verify the local speech model.
- [ ] (AI) Establish baseline fixtures and inspect bridge lifecycle, negotiated versions, cancellation, client deadlines, enabled engines and representative PDF failure. Record any gaps separately from the original incident.
- [ ] (AI) Verify PostgreSQL package and socket paths, peer mapping for the confined bridge and local clients, startup ordering and restart behavior. Use a least-privileged runtime identity. Avoid executing application queries as the existing privileged yi role. Choose a pinned client with bounded connections, parameter binding, statement deadlines and cancellation.
- [ ] (AI) Extend the advisory-locked `mcp_v1` creation statements with schema version checks and explicit upgrade steps. Separate schema ownership from runtime grants. Test fresh creation, repeat migration, competing startups, schema mismatch and rollback in a disposable database.
- [ ] (AI) Verify the PostgreSQL reads, generation-guarded writes and 1 GiB eviction policy. Check whether login scope and processing versions isolate all clients. Cover concurrent writers, outages, invalidation, clock changes, byte caps and parseable cached JSON. Confirm packaged workers have no remaining SQLite dependency.
- [ ] (AI) Verify advisory-locked admission, per-backend ticket order, global and origin limits, pacing and shared cooldowns in `execution.ts`. Check fairness across backends and ensure the 150-second active lease covers all admitted work. Test worker death, database restart and lost leases. Cache hits and polls must use no upstream slots.
- [ ] (AI) Exercise transient retries, Retry-After handling, coalescing and independent waiter cancellation. Preserve search's single retry budget. Never replay ambiguous POST failures. Check the opt-in per-attempt metrics for privacy and aggregate them for the benchmark.
- [ ] (AI) Finish MIME search tests for normalization, wildcards, mixed engines, misleading hints, partial results and untouched unfiltered envelopes. Verify ranking before the per-engine cap and original paging.
- [ ] (AI) Verify safe retrieval with controlled redirects, DNS rebinding, denied addresses, restricted responses and bounded streams. Isolate parsers and cap decoded resources, output and temporary storage. Preserve HTML rendering and distinguish empty, unsupported, degraded and failed conversions.
- [ ] (AI) Exercise the adapters with real processor fixtures for HTML, PDF, structured text and local timestamped audio extraction, then scanned PDF OCR, EPUB, feeds, Office, video audio and images. Document range units, continuation identity, processor versions, provenance and unsupported cases. Keep local inference on the authorized path.
- [ ] (AI) Validate async submission and job status, result and cancel with isolated sessions, immutable terminal results, expiry, disconnect and restart. Validate the policy examples against OpenCode, DSH and the proxy.
- [ ] (AI) Review package installation, rendered client and service configuration, strict TypeScript, Node tests and Nix build. Exercise the confined service and peer authentication in a VM. Benchmark 1, 10 and 50 mixed calls across processes with warm and cold caches, throttling, timeouts and long media. Record throughput, p50/p95, resource use, fairness and observed limits.
- [ ] (User) Verify live local and remote calls before retiring the old cache.

## Rollout order

The initial rollout is complete. For follow-up changes, validate the database and isolation in a disposable environment, then test cache and scheduler together across workers. Package and verify clients before switching yifuwuqi workers together. Check yitaishi through the bridge. On failure drain workers and restore the previous package and configuration together. Preserve both stores. Do not drop database objects or delete SQLite files during rollback.

## Open questions

- Is a cold cache acceptable, or must any existing entries be imported within their original authorization boundary?
- Which local identities need access beyond yi and the bridge, and can a dedicated local service own all database access?
- Does the bridge preserve session affinity for polling, or is authenticated shared job storage necessary?
- Which sandboxed processors and local speech models are available from the pinned inputs, and what limits do the controlled measurements support?
