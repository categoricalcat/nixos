# Firecrawl MCP 1.7

This revision needs PostgreSQL and a coordinated rollout. No build, client compatibility or throughput results have been recorded.

## Client contract

| Client path                | Default                    | Async                                   |
| -------------------------- | -------------------------- | --------------------------------------- |
| yifuwuqi stdio             | Synchronous on one process | Keep that process open                  |
| yitaishi through mcp-proxy | Synchronous                | Requires verified worker affinity       |
| OpenCode and DSH           | Use synchronous tools      | Polling and client deadlines unverified |

Only tools are advertised. Supported protocol labels are 2024-11-05, 2025-03-26 and 2025-06-18. No native task support is assumed.

- Search accepts `mimeTypes` with 1–32 trimmed entries up to 255 characters. Exact names, `type/*` and `*/*` are ORed. One original query uses upstream paging. Within each engine, stable likely matches precede other hits before the top-ten cap. Round-robin order is retained. The response contains `answer`, aligned `evidence` and an `omitted` count. A declared type takes precedence over a filename. Neither verifies a resource. Omit the preference for the legacy envelope.
- Search, scrape and map accept `async: true`. The receipt contains `jobId`, state, submission time in Unix milliseconds and `retryAfterMs`. Use `job` with the same ID and action `status`, `result` or `cancel`. Wait at least the suggested delay with jitter. Result before completion returns status. Terminal result returns the normal text or tool error. Queued and running jobs can succeed, fail or be cancelled. Cancellation is idempotent. A cache hit can finish directly from queued.
- IDs are opaque bearer capabilities within one server process. Do not share them. Closing stdin cancels work. Restart loses all jobs. Five minutes after completion unknown and expired IDs share one error. At most 128 retained jobs, 128 outstanding callers and 128 control calls per second per process. Detached results above 1 MiB fail. No submission replay guarantee.
- Identical same-process requests share work. Cancelling one listener releases its interest. Forced refresh always starts a separate generation. PostgreSQL sequences order writes. JSON hits preserve the raw result. Only Markdown gets a cache notice. Search cache hits use the last good SearXNG listing and never wait for a refresh.

## Retrieval

| Family                                        | Code path              | Limits and evidence                                                                            |
| --------------------------------------------- | ---------------------- | ---------------------------------------------------------------------------------------------- |
| HTML and XHTML                                | Firecrawl              | Existing format and tag controls                                                               |
| Declared PDF and text/data                    | Firecrawl conversion   | Metadata only, original structure and completeness unverified                                  |
| PDF                                           | Poppler and Tesseract  | Up to ten pages from a one-based start. OCR on blank text only                                 |
| UTF-8, JSON, CSV, TSV, XML, RSS, Atom         | Original text          | Preserves enclosure references without following links                                         |
| EPUB, DOCX, XLSX, PPTX, ODT, ODS, ODP, RTF    | ZIP/XML or unrtf       | Basic text, cells or ordered parts. Complex formatting, formulas and reading order can be lost |
| JPEG, PNG, TIFF, WebP, SVG                    | OCR or SVG text        | Decoder support unverified. SVG is never rendered                                              |
| MP3, WAV, AAC, FLAC, Ogg, MP4, WebM, Matroska | FFmpeg and whisper-cli | Local model required. Source-relative millisecond offsets, no speaker or visual analysis       |

All local paths are experimental and disabled without an approved resource provider. No real-world fixture quality has been established. Unsupported types, missing processors and extraction failures can return errors. No automatic retry of a blocked resource.

`scrape` accepts `segment` with `document`, `page:11` or `seconds:0-90`. Time uses integer seconds and an exclusive end, up to 900 seconds. Explicit HTML options conflict. HTML responses require a new scrape without `segment`. Page selectors require a PDF. Segments bypass storage and can redownload the source. There is no version-bound continuation yet. Range requests should be checked against the same source revision.

The optional `FIRECRAWL_RESOURCE_SOCKET` interface sends a JSON URL by POST to `/resource` over an absolute local Unix socket. Only HTTP 200 with `X-Resource-Policy: allowed`, `X-Final-URL` and identity encoding is accepted. No provider is installed. Keep this unset until a trusted provider independently enforces routing, destination and connection pinning, redirect checks, access policy, response bounds and egress restrictions. Never point it at an arbitrary proxy. `FIRECRAWL_SPEECH_MODEL` must be a trusted local model on yifuwuqi. No runtime download is performed.

The TypeScript worker uses Nix-pinned fflate and saxes for ZIP and XML parsing. It uses a separate bubblewrap namespace, a read-only store, private temporary space and resource limits. Validate namespace availability under confinement, pixel and duration budgets, aggregate memory and process cleanup before enabling. Input limits are 32 MiB for documents and 256 MiB for media. Parser JSON is limited to 256 KiB.

## Operations

The yifuwuqi host PostgreSQL service owns the dedicated database registration. The client uses psql over the Unix socket with peer authentication and sets the database role before application SQL. The bridge supplies `FIRECRAWL_QUEUE_USER=firecrawl-mcp` explicitly. Local clients use their login name. SQL transactions are serialized per process. Each transaction waits at most 10 seconds for its turn and execution and stops when its request is cancelled. Schema creation uses a transaction advisory lock. The cache is scoped by login and optional `FIRECRAWL_CACHE_SCOPE`. It is cold after migration. Old SQLite files remain available for rollback. Search freshness defaults to one hour, scrape and map to 24 hours. Payload eviction starts above 1 GiB. Individual payloads over 8 MiB are skipped.

Admission requires a working coordinator even on a cache failure. All workers must use identical settings. The prefix for these variables is `FIRECRAWL_`.

| Setting     | Initial value |
| ----------- | ------------: |
| CAPACITY    |           128 |
| ACTIVE      |             8 |
| ORIGIN      |             2 |
| SEARCH      |             3 |
| WEB         |             5 |
| DOCUMENT    |             2 |
| MEDIA       |             1 |
| INTERVAL_MS |           100 |

Queue entries expire after 30 seconds. Active permits expire after 150 seconds. Starts are paced per backend with burst one. Admission is FIFO among eligible origins within each backend. The caps count wrapper attempts. Internal engine fan-out is unmeasured. Search has at most two query attempts including the envelope retry. Firecrawl POSTs are never automatically replayed. The work signal expires after 180 seconds. Client deadlines may be shorter. Set `FIRECRAWL_METRICS=1` for queue and service times on stderr without URLs.

The package check creates a disposable PostgreSQL cluster with its socket in `$TMPDIR/mcp-test-socket` for the Node test suite, including the TypeScript parser fixtures. In that same isolated environment, `node --test benchmark.ts` exercises 1, 10 and 50 mixed calls with mocked upstreams. Timing covers the wrapper and database. CPU and peak RSS describe the Node process only. Measure PostgreSQL, parser processes, disk and model utilization independently. Test multiple real bridge processes, worker death and database restart before rollout. No performance target has been validated.
