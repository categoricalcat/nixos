# Firecrawl MCP 1.7

PostgreSQL-coordinated MCP server for local SearXNG discovery and Firecrawl retrieval. Unit checks (`100` tests in `checkPhase`) and multi-process benchmarks against PostgreSQL 18 are verified; live host switch verification runs after deployment to `yifuwuqi`.

## Client contract

| Client path                       | Default                         | Async                                                                       |
| --------------------------------- | ------------------------------- | --------------------------------------------------------------------------- |
| `yifuwuqi` stdio                  | Synchronous on one process      | Keep that process open; advertises `async` and `job`                        |
| `yifuwuqi` `mcp-proxy` (`:24012`) | Synchronous (`DISABLE_ASYNC=1`) | Disabled (`job` and `async: true` return `async_requires_isolated_session`) |
| OpenCode and DSH                  | Synchronous tools               | Shared HTTP proxy stays synchronous                                         |

Only tools are advertised. Supported protocol labels are `2024-11-05`, `2025-03-26` and `2025-06-18`. No native MCP task support is assumed.

- Search accepts `mimeTypes` with `1–32` trimmed entries up to `255` characters. Exact names, `type/*` and `*/*` are ORed. One original query uses upstream `pageno`. Within each engine, stable likely matches precede other hits before the top-ten cap. Round-robin order is retained. The filtered response contains `answer`, aligned `evidence` and an `omitted` count. A declared type takes precedence over a filename. Neither verifies a resource. Omit `mimeTypes` for the unfiltered envelope.
- When `FIRECRAWL_DISABLE_ASYNC` is unset, `search`, `scrape` and `map` accept `async: true`. The receipt contains `jobId`, `state`, `submittedAt` in Unix milliseconds and `retryAfterMs`. Use `job` on the same session with `action` `status`, `result` or `cancel`. Terminal results are immutable for `300_000 ms`, after which unknown and expired IDs return `unknown_or_expired_job`. At most `128` retained jobs, `128` outstanding callers and `128` `job` calls per second per process; detached results above `1 MiB` fail with `result_too_large`.
- Identical in-process requests coalesce via `flights`. Cancelling one listener releases its interest; forced refreshes (`maxAge: 0`) bypass shared flights. PostgreSQL sequences order cache writes (`mcp_v1.generation`). JSON hits preserve the raw payload cleanly; Markdown hits append `[cached ... ago; pass maxAge: 0 to revalidate]`. Search cache hits validate against the last good SearXNG `/config` listing without waiting for a refresh.

## Retrieval

| Family                                        | Code path                | Limits and verification                                                                             |
| --------------------------------------------- | ------------------------ | --------------------------------------------------------------------------------------------------- |
| HTML and XHTML                                | Firecrawl                | Existing format and tag controls                                                                    |
| Declared PDF and text/data                    | Firecrawl conversion     | Metadata only; original structure and completeness depend on Firecrawl                              |
| PDF                                           | Poppler and Tesseract    | Up to 10 pages per `page:N` window; OCR runs on blank text pages after pixel-budget checks          |
| UTF-8, JSON, CSV, TSV, XML, RSS, Atom         | Original text            | Preserves enclosure references without following links                                              |
| EPUB, DOCX, XLSX, PPTX, ODT, ODS, ODP, RTF    | ZIP/XML or `unrtf`       | Verified on package fixtures; rejects XML `DOCTYPE`, huge archives, and `vbaProject.bin` macros     |
| JPEG, PNG, TIFF, WebP, SVG                    | OCR or SVG text          | PNG/JPEG/WebP/TIFF enforce `16,384 px` dimension and `40 MP` budgets before OCR; SVG stays text     |
| MP3, WAV, AAC, FLAC, Ogg, MP4, WebM, Matroska | FFmpeg and `whisper-cli` | Requires `FIRECRAWL_SPEECH_MODEL`; rejects `start >= duration`; source-relative millisecond offsets |

All local binary extraction is gated behind an approved resource provider (`FIRECRAWL_RESOURCE_SOCKET`). By policy on `yifuwuqi`, `FIRECRAWL_RESOURCE_SOCKET` and `FIRECRAWL_SPEECH_MODEL` remain unset so direct network fetches stay disabled (`resource_service_unavailable` / `speech_model_unavailable`) until a policy proxy and local Whisper model are provisioned.

`scrape` accepts `segment` (`document`, `page:N` up to 6 digits, or `seconds:START-END` up to `900s`) and optional `sourceVersion` (`sha256:...` digest or `etag`) for continuation checks. Mismatched `sourceVersion` rejects with `source_version_mismatch` before invoking any parser. Explicit HTML options conflict with `segment`; `sourceVersion` requires `segment`; HTML responses fail with `segment_requires_non_html`. Segments bypass cache storage.

When configured, `FIRECRAWL_RESOURCE_SOCKET` sends `{ url }` by `POST /resource` over an absolute local Unix socket and accepts only HTTP `200` with `X-Resource-Policy: allowed`, HTTP(S) `X-Final-URL` (no credentials), and identity encoding. The TypeScript worker (`extract.ts`) uses pinned `fflate` and `saxes` inside `bubblewrap` (`--unshare-all --clearenv --ro-bind /nix/store /nix/store`) under `prlimit` (`48 MiB` file limit), enforcing `32 MiB` document input, `256 MiB` media input, `256 KiB` JSON output, and `16,384 px` / `40 MP` pixel limits.

## Operations

The `yifuwuqi` PostgreSQL 18 cluster owns database `firecrawl-mcp` with separated schema ownership and DML runtime roles:

- `firecrawl-mcp-migrate.service` (`DynamicUser`, `User=firecrawl-mcp-owner`, `confinement.enable = true`) runs `firecrawl-mcp --migrate` before `firecrawl-mcp.service` starts, initializing/migrating schema `mcp_v1` (currently `SCHEMA_VERSION = 2` tracked in `mcp_v1.schema_version`).
- `firecrawl-mcp.service` (`User=firecrawl-mcp`, `confinement.enable = true`) runs `mcp-proxy` on `100.69.0.6:24012` with `FIRECRAWL_DISABLE_ASYNC=1` and runtime role `firecrawl-mcp`, which holds only DML grants on `results`, `permits`, and `pacing` and `SELECT` on `schema_version` (`SELECT` on sequences).
- All database access uses pinned `pg` (`8.23.1`) over the Unix socket with peer authentication (`max: 4` pooled connections, parameterized `$1..$N` queries, `3s` statement/lock timeout, `5s` query timeout, `10s` transaction budget, and raw `CancelRequest` on `AbortSignal`). Unmatched local users are rejected on database `firecrawl-mcp`; `yi` connects with peer auth and executes `SET LOCAL ROLE "firecrawl-mcp"`. Zero `psql` subprocesses or SQLite libraries exist in the JS runtime (`util-linux` `bin` brings `liblastlog2` -> `sqlite` in the OS closure).

Cache scope is `session_user || ':' || FIRECRAWL_CACHE_SCOPE`. Freshness defaults to `1h` for `search` and `24h` for `scrape`/`map`; payload eviction removes oldest `(created DESC, generation DESC)` rows above `1 GiB`, and individual entries over `8 MiB` are skipped. Cutover is cold (legacy SQLite cache files are obsolete).

Admission fails closed when PostgreSQL is unavailable. All coordinators share identical limits configured via `FIRECRAWL_`:

| Setting       | Initial value |
| ------------- | ------------: |
| `CAPACITY`    |           128 |
| `ACTIVE`      |             8 |
| `ORIGIN`      |             2 |
| `SEARCH`      |             3 |
| `WEB`         |             5 |
| `DOCUMENT`    |             2 |
| `MEDIA`       |             1 |
| `INTERVAL_MS` |           100 |

Queued leases expire after `30s`; active leases expire after `150s` (`ACTIVE_LEASE_MS`) with `work` abort propagation (`180s` job flight ceiling). HTTP `429`/`503` writes shared cooldowns into `mcp_v1.pacing` clamped to `[1000 ms, 86_400_000 ms]`. Set `FIRECRAWL_METRICS=1` to log `{ backend, outcome, queueMs, serviceMs }` JSON lines on stderr without URLs or origin hashes.

Against a temporary PostgreSQL 18 cluster in `/tmp`, `node --test benchmark.ts` (4 worker child processes at sizes `1`/`10`/`50` across `warm`, `cold`, `fault`, and `media` modes) reached `~20,035 req/s` (`p50 = 2.1 ms`) for `50` warm cache hits, `~5.0 req/s` (`0` failures) for `50` cold paced requests, and `0` failures in concurrent `media` + `search` mixes at `<= 136.5 MiB` (`139,776 KiB`) peak worker RSS. The runtime closure of `.#firecrawl-mcp` is `2.3 GiB` (dominated by processors and `nodejs_26`) with zero `postgresql` packages.
