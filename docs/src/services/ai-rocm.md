# AI & Local Inference Infrastructure

This document details the self-hosted LLM inference stack, Vulkan acceleration, declarative model registry, router-mode serving, agent tooling, and companion web interfaces.

______________________________________________________________________

## 1. Inference Topology

```text
┌─────────────────────────────────────────────────────────────────────────┐
│                     yifuwuqi (24/7 Core Server)                         │
│  AMD Ryzen 9 6900HX · Radeon 680M APU (4 GiB VRAM + 9.65 GiB GTT)       │
│  llama-cpp.service (Vulkan RADV · 127.0.0.1:11436 · --models-max 1)     │
│   ├─ ornith-1.5-9b-uncensored               (Q6_K     · 64k · think on) │
│   └─ starry-ocean-12b          (i1-Q6_K   · 32k · thinking off)        │
└───────────────────┬───────────────────────────────┬─────────────────────┘
                    │ loopback                      │ loopback
                    ▼                               ▼
         ┌────────────────────┐          ┌────────────────────┐
         │ SillyTavern UI     │          │ Opencode Agent     │
         │ (:24000 Web UI)    │          │ (:24010 / CLI)     │
         └─────────┬──────────┘          └──────────┬─────────┘
                   │ Tailscale (:11436 / :11437)    │ Tailscale (100.69.0.4:11436)
                   ▼                                ▼
┌─────────────────────────────────────────────────────────────────────────┐
│                     yitaishi (24 GiB Workstation)                       │
│  AMD Ryzen 7 7700X · Radeon RX 7900 XTX (24 GiB GDDR6 · gfx1100)        │
│  llama-cpp.service (Vulkan RADV · 127.0.0.1,100.69.0.4:11436 · max 1)   │
│   ├─ paintedfantasy-v3-24b       (Q4_K_M    · 64k ctx · thinking off)   │
│   └─ smaug-27b-uncensored        (Q4_K_M    · 96k ctx · thinking on)   │
│  sd-cpp.service (Vulkan RADV · 0.0.0.0:11437 · tailscale0 + localhost)  │
│   └─ chroma1-hd                  (Q8_0 · 1024x1024 · --offload-to-cpu)  │
└─────────────────────────────────────────────────────────────────────────┘
```

______________________________________________________________________

## 2. Router-Mode Model Serving (`modules/services/ai/llama-cpp.nix`)

- **Vulkan Backend**: Configured via `services.llama-cpp-node.backend = "vulkan"` (`rocmSupport = false` explicitly so hosts with global `nixpkgs.config.rocmSupport = true` reuse the cached Vulkan-only `llama-cpp` build). Uses Vulkan compute rather than ROCm on the Ryzen 680M APU because ROCm (`gfx1030` binaries forced onto `gfx1035`) corrupts memory beyond ~4–5k tokens.
- **Native Router Mode (`--models-preset` + `--models-max 1`)**: Each host runs a single `llama-cpp.service` router on port `11436` (`modules/addresses.nix`). The router starts in `<0.1s` with `0 MiB` GPU memory allocated, loads models on demand when requested by model ID, and LRU-evicts any loaded model before spawning the alternate preset so two models can never simultaneously OOM VRAM/GTT.
- **Preset Optimizations**: Child instances inherit `--device Vulkan0` and `--split-mode none` (pinning execution to `Vulkan0` and preventing context creation or tensor splits on `yitaishi`'s `512 MiB` `gfx1036` iGPU), `-ngl 99`, `-fa on` (FlashAttention), `--cache-type-k q8_0 --cache-type-v q8_0`, `--parallel 1`, `--jinja`, `--no-mmproj`, `dedup-cache-models = true` (hiding raw `[cache]` duplicates in `/models`), and `--sleep-idle-seconds 300`.
- **Idle unload**: After 300s with no requests the child sleeps. `llama-cpp-idle-unload.service` streams `/models/sse` and immediately `POST`s `/models/unload` when a model enters `sleeping`, which exits the child and releases its RAM and swap. The next request loads the model again.
- **Network Binding**: Loopback-only (`127.0.0.1:11436`) on `yifuwuqi`; loopback plus Tailscale (`127.0.0.1,100.69.0.4:11436`, firewall-scoped to `tailscale0`) on `yitaishi`.

______________________________________________________________________

## 3. Central Model Registry (`modules/services/ai/models.nix`)

`models.nix` declares two hardware-sized uncensored LLM models per host (one reasoning/tool model and one roleplay model) plus the uncensored `chroma1-hd` diffusion model on `yitaishi`:

| Model ID                           | Target Host | Port    | Context / Resolution | Quantization | Source Repository                                     | Notes                      |
| ---------------------------------- | ----------- | ------- | -------------------- | ------------ | ----------------------------------------------------- | -------------------------- |
| `ornith-1.5-9b-uncensored`         | `yifuwuqi`  | `11436` | `65536`              | `Q6_K`       | `bowmanslayer/Ornith-1.5-9B-Uncensored-GGUF`          | Tools: Yes, Reasoning: Yes |
| `starry-ocean-12b-uncensored`      | `yifuwuqi`  | `11436` | `32768`              | `i1-Q6_K`    | `mradermacher/G4-Starry-Ocean-12B-heretic-i1-GGUF`    | Tools: No, Reasoning: No   |
| `paintedfantasy-v3-24b-uncensored` | `yitaishi`  | `11436` | `65536`              | `Q4_K_M`     | `bartowski/zerofata_MS3.2-PaintedFantasy-v3-24B-GGUF` | Tools: No, Reasoning: No   |
| `smaug-27b-uncensored`             | `yitaishi`  | `11436` | `98304`              | `Q4_K_M`     | `abacusai/Smaug-Uncensored-GGUF`                      | Tools: Yes, Reasoning: Yes |
| `chroma1-hd`                       | `yitaishi`  | `11437` | `1024x1024`          | `Q8_0`       | `silveroxides/Chroma1-HD-GGUF`                        | Uncensored 8.9B Flux DiT   |

______________________________________________________________________

## 4. Uncensored Image Generation (`modules/services/ai/sd-cpp.nix`)

- **Engine (`pkgs.stable-diffusion-cpp`)**: Runs `sd-server` built with `vulkanSupport = true` and `rocmSupport = false`, pinned to `--backend vulkan0` on `yitaishi`'s RX 7900 XTX (`24 GiB` VRAM).
- **Native Web UI**: Builds the frontend pinned inside the same stable-diffusion.cpp source and serves it at `https://sd-cpp.aset.love` through yirukou (`http://100.69.0.4:11437/` over Tailscale). It exposes exact prompts, seeds, dimensions, guidance, init/reference/mask/control images, high-resolution passes, previews, and cancellation without loading another model server.
- **VRAM Coexistence (`--offload-to-cpu`)**: Keeps source parameters in host RAM, prefetches and caches GPU replicas while sampling, then reclaims them after the request so `smaug-27b-uncensored` can load later. A 1024x1024 probe held the RX 7900 XTX at 100% utilization and 350–392 W with about 12 GiB total VRAM in use; idle usage returned to about 2 GiB.
- **Verified Cache (`sd-cpp-fetch`)**: A background service verifies every artifact against its pinned SHA256 digest, downloading missing or mismatched weights into `/var/cache/sd-cpp` before starting `sd-server` without delaying activation.
- **Network Scope**: Listens on port `11437`, restricted by systemd `IPAddressAllow = [ "localhost" "100.64.0.0/10" ]` and `yitaishi`'s `tailscale0` firewall rule.

______________________________________________________________________

## 5. AI Client Ecosystem & Web Interfaces

### 5.1 SillyTavern Companion (`modules/services/ai/sillytavern.nix`)

- **Domain**: `https://sillytavern.aset.love` (proxied to loopback port `24000` via local ingress).
- **Security & Isolation**: Dedicated non-root user `sillytavern` under strict systemd hardening, `StateDirectoryMode = "0700"`, `UMask = "0077"`, `0700` data directory permissions, `0600` config/settings, loopback-only (`listen = false`), host validation restricted to `sillytavern.aset.love` plus IP/localhost requests, single passwordless `default-user` (`enableUserAccounts = false`), and `minLogLevel = 1` (`INFO`) so prompt/reply debug payloads never reach journald or Loki.
- **Declarative Config & Profiles**: Ordered after `llama-cpp.service`. `config.yaml` is generated via `pkgs.formats.yaml` (with `hostWhitelist.enabled = true`, `hostWhitelist.hosts = [ "sillytavern.aset.love" ]`, `hostWhitelist.scan = false`, `browserLaunch.enabled = false`, `extensions.autoUpdate = false`; SillyTavern populates omitted upstream defaults from `default/config.yaml` on startup), `OpenAI Settings/Nix - <model>.json` seeds per-model presets (omitting mutable `prompts`/`prompt_order`), and `settings.json` receives an idempotent startup overlay derived directly from `models.nix` and `hosts.nix`:
  - **Default Active Chat Profile**: `yifuwuqi / starry-ocean-12b-uncensored` (`http://127.0.0.1:11436/v1`, `chat_completion_source = "custom"`, `openai_max_context = 32768`, `openai_max_tokens = 4096`, `temp_openai = 0.9`, `top_p_openai = 1`, `min_p = 0.05` + `top_k = 0` in `custom_include_body`, `custom_prompt_post_processing = "merge"`, `preset_settings_openai = "Nix - starry-ocean-12b-uncensored"`, `bind_preset_to_connection = true`, `media_inlining = false` since local LLMs have `--no-mmproj`, `power_user.reasoning.auto_parse = true`).
  - **Connection Manager (`nix:*`)**: Exposes all four uncensored LLM profiles (`nix:yifuwuqi:ornith-1.5-9b-uncensored`, `nix:yifuwuqi:starry-ocean-12b-uncensored`, `nix:yitaishi:paintedfantasy-v3-24b-uncensored`, and `nix:yitaishi:smaug-27b-uncensored`), switching per-model OpenAI presets (`Nix - <model>`), context lengths, samplers/DRY, output caps (`16384` tokens on reasoning models vs `4096` on non-reasoning), `prompt-post-processing` (`merge` vs `semi_tools`), and `reasoning-template` (`Blank` vs `Think XML`) while preserving user-created profiles and unrelated UI state. Smaug inherits its supported `reasoning_effort = "xhigh"` from `models.nix`; Ornith receives no unsupported effort value.
  - **Image Generation (`sdcpp`)**: Preconfigured for `chroma1-hd` on `http://100.69.0.4:11437` (`sampler = "euler"`, `scale = 3.5`, `steps = 20`, `1024x1024`, `refine_mode = true` prompt editing).
  - **UI font**: `data/_css/user.css` sets `--mainFontFamily` and `--monoFontFamily` to the theme face Maple Mono NF CN. Bundled Noto Sans has no CJK, so Chinese was falling back to a different face. The local ingress serves Regular, Italic, Bold, and Bold Italic from that font package at `/theme-fonts/`; `local()` uses the installed face and skips the download. Other lines in `user.css` are kept across restarts.

### 5.2 Opencode Agent (`modules/services/opencode.nix`, `users/programs/opencode.nix`)

- **Domain**: `https://opencode.aset.love` (proxied to port `24010`).
- **Providers**: Exposes `deepseek` and `yitaishi` (`127.0.0.1:11436` on `yitaishi`, `100.69.0.4:11436` over Tailscale elsewhere) everywhere, plus `local` (`127.0.0.1:11436`) only on `yifuwuqi`, whose router is loopback-only. The Firecrawl MCP is registered only on `yifuwuqi`, where the Firecrawl API listens on `localhost:24002`; its tools are wired into the `research`, `build`, and `plan` agents there.
- **Config shape (OpenCode 2)**: everything lives in v2 keys — `policies` (`provider.use`, `websearch.use`, and `tool.use`), per-agent `agents.<name>.permissions`, `websearch = false`, and `providers.<id>.{package,settings,models}` with per-model `limit`/`capabilities`/`compatibility` (`reasoningField` is emitted only for reasoning-enabled models). `agent.tools`, `agent.permission`, `enabled_providers`, `agent.variant`, and `contextWindow` are v1 keys that v2 silently drops or migrates into a trailing `* * deny`; `programs.opencode.validateFiles.config` fails the build if one returns.
- **Invariant denies (`policies`)**: `tool.use` runs as a post-evaluation hook in `Permission.evaluate` across every agent and after saved approvals, avoiding both agent-rule shadowing and top-level `permissions` leakage into locked-down built-in agents (`summary`, `title`, `explore`, `general`). It denies built-in `websearch` (disabling the bundled Exa plugin on all hosts alongside `websearch = false` and `websearch.use`), the forbidden `shell:*` binaries (leaving `ai-ssh` allowed), and secret directories (`secrets`, `persist/keys`, `.ssh`) on `read`/`edit`/`external_directory` using the four exact `U2` wildcard forms (`dir`, `dir/*`, `*/dir`, `*/dir/*` — `U2` turns `*` into `.*` with no globstar semantics, and `FileAccess` produces relative paths without leading `/` inside the workspace and paths without trailing `/` for directory reads). Boundary: `external_directory` gates `grep`/`glob`/`shell` outside the workspace (`/run/secrets`, `/persist/keys`, `~/.ssh`), whereas workspace-interior `grep`/`glob` checks only the search pattern (`secrets/` in git holds only sops ciphertext), and starting a session with `cwd` directly inside a secret directory omits the parent segment.
- **Agents**: on all hosts, `build` is the default and `plan` uses `#max` reasoning, both with `subagent` set to `ask`. On `yifuwuqi`, `build` and `plan` inherit the Firecrawl MCP tools under built-in `* * allow`, and `research` is added as a read-only, web-only primary agent (allows `read`/`grep`/`glob`/`skill`, `webfetch`, `question`, and the three `firecrawl_*` tools after a blanket deny — no `edit`, `shell`, `subagent`, or built-in `websearch`).
- **Always-on rules**: `~/.config/opencode/AGENTS.md` is generated from the `isRule` policies (sharing a single `AGENTS.md` derivation with Zed and DeepSeek Harness), so the etiquette and code-quality bodies load into every session without a tool call; skills under `~/.opencode/skills` remain available for task-specific guidance.

### 5.3 DeepSeek Harness (`users/programs/deepseek-harness.nix`)

- **Package**: `pkgs.deepseek-harness` from the pinned nixpkgs (`dsh` 0.2.2-rc.3).
- **Web UI**: `dsh.service` on `yifuwuqi` only, `yi:yi`, loopback `127.0.0.1:24011`. `yirukou` publishes it at `https://dsh.aset.love` the same way as OpenCode: TLS and the Authelia gate on `yirukou`, then the local ingress, which keeps the browser `Host`. `--public-url` and `--trusted-host` name that origin. A package patch (`modules/services/dsh-disable-browser-auth.patch`) bypasses this release's launch-token check, so the bare domain works immediately and the Authelia gate is the only login; dsh's Host/Origin fence still guards `/api`.
- **Hardening**: the unit uses the same `agentMinus` set as OpenCode, `SystemCallFilter` included. The baseline filter kills with `SIGSYS`, never `EPERM`: dsh's `workspace-changes` plugin copies `.git/index` with `fs.copyFile` at the end of every turn and libuv's copyfile calls `fchown` (`@chown` ⊂ `@privileged`), which showed as `status=31/SYS` and "The DSH process exited before this turn finished" in the UI; `dsh-sandbox-local` additionally wraps every bash tool call in `bwrap`, which needs `@mount`, `pivot_root`, and `capset`, so appending `@chown` as the Node units do would not be enough. dsh alone also drops `ProtectKernelTunables` and `ProtectKernelLogs` and sets `ProtectHostname=private`: the first two overmount paths inside `/proc` and `ProtectHostname=true` read-only binds `/proc/sys/kernel/{hostname,domainname}`; those mounts are locked in bwrap's user namespace, and the kernel then refuses the fresh procfs bwrap's PID namespace needs, so the sandbox probe fails and every confined bash call is rejected as `SANDBOX_UNAVAILABLE` ("no sandbox backend is usable on this host"). Landlock is not a fallback here because the nixpkgs build ships no `landlock-run` binary. Because `bwrap` mounts a fresh `--tmpfs /tmp` before bind-mounting `additionalWritableRoots`, `~/.dsh/cordis.patch.yml` configures `sandbox-policy` with `mode = "workspace-write"` and `additionalWritableRoots = [ "/tmp/ai" ]`, and `dsh.service` creates `/tmp/ai` inside its `PrivateTmp` via `ExecStartPre` (host `/tmp/ai` is created fleet-wide by `modules/common.nix`), so native file tools and sandboxed bash share `/tmp/ai` per `etiquette` §8.
- **Policies & skills**: `~/.dsh/AGENTS.md` (`users/home/ai-policies.nix`) feeds the always-on `isRule` policies (`etiquette`, `code-quality`) into `dsh-agent-instructions` on every host; all four skills and their `references/` reach `dsh-skill-filesystem` through the shared `~/.agents/skills` root. Unlike OpenCode, dsh 0.2.2-rc.3 has no declarative tool-call deny list for secret paths or commands — enforcement comes from the `AGENTS.md` rules plus `workspace-write` bwrap confinement and `dsh.service`'s `NoNewPrivileges`/`CapabilityBoundingSet=""`.
- **MCP**: on `yifuwuqi` the home patch adds a `mcp-manager` row whose `servers` map is generated from `programs.mcp.servers` (`users/home/mcp.nix`), so the Firecrawl MCP is the same declaration OpenCode, Cursor, and Claude Code consume. Tools appear as `mcp__firecrawl__firecrawl_search` / `_scrape` / `_map`. Both `dsh.service` and `opencode.service` order after `searx.service` and include `services.searx.{package,settings}` in `restartTriggers` so a SearXNG deploy stops old `searx` first and restarts both daemons to refresh their cached `tools/list` schema (`firecrawl-mcp` retries transient cold-start connect errors while SearXNG finishes initializing).
- **Agent teamwork**: composed by the shipped bundles on every host (`agent-team`, `tool-agent-team`, `subagent`, spawn/fork providers; `ui-agent-team` in the web bundle). It is a per-session switch, "Enable agent teamwork" in the root Session's model menu; new Sessions default to off and no Nix config touches it.
- **Routes**: `$HOME/.dsh/cordis.patch.yml` is the home patch, which outranks each profile's own patch. `yitaishi` points at Smaug (`127.0.0.1:11436` on that host, `100.69.0.4:11436` elsewhere). `local` / Ornith is added only on `yifuwuqi`, and that host's default model is Ornith; every other host defaults to Smaug. Both routes speak `openai-completions` with `supportsDeveloperRole = false`, `maxTokensField = max_tokens`, and `thinkingFormat = qwen-chat-template`. Context windows and provider-level `defaultMaxTokens` (`32768`) come from `opencodeModelsForHost`; per-model `maxTokens` is omitted so `dsh-llm-pi-ai` does not stamp a fixed request cap and `pi-ai`'s `clampMaxTokensToContext` fits `max_tokens` dynamically to the remaining window up to `32768`.
- **Compaction**: upstream `dsh-compaction-basic` defaults `headroomTokens` to `65536` (sized for a 1M cloud window), leaving `contextWindow - headroomTokens <= 0` on 64k Ornith and silently disabling auto-compaction (`TargetPressureConfigError`). `modules/services/dsh.nix` lowers that default in `postPatch` to `headroomTokens = 16384` (which `compaction-basic`'s own summary `maxTokens` inherits) for all web presets (whose `compaction-basic` rows sit nested inside `preset-*.config.plugins`), and `~/.dsh/cordis.patch.yml` mirrors it on the top-level `compaction-basic` row for CLI. With no fixed per-model `maxTokens` subtracted (`reservedCompletionTokens = 0`), auto-compaction triggers at `78,643` tokens on Smaug (80.0%, retaining `15.7k`, `19.7k` free) and `49,152` on Ornith (75.0%, retaining `10.5k`, `16.4k` free).
- **Credential**: `LLAMA_CPP_API_KEY=local` in the user session. The router does not check it. `DSH_TELEMETRY_DISABLED=1` opts out of the feedback exporter.
- **yifuwuqi slot**: `--models-max 1` unloads the resident preset before loading the one a request names. Ornith is the STEM option (this harness, OpenCode). Starry Ocean is the RP option (SillyTavern) and stays `tools = false`, so it is not a harness route. A SillyTavern request after a harness turn loads Starry and drops Ornith, and the reverse.

### 5.4 Firecrawl MCP Server (`packages/firecrawl-mcp`)

- **Strictly-Type-Checked Stdio Bridge**: Custom MCP server — strictest-`tsc` type-checked at build, example- and seeded-property-tested at check (`node --test` against mocked HTTP; not formal verification), zero runtime dependencies (Node native type stripping), registered only on `yifuwuqi`. One module per tool (`search.ts`, `scrape.ts`, `map.ts`) behind a JSON-RPC entry (`firecrawl-mcp.ts`) that dispatches on own keys only and rejects any argument the tool's schema does not list. `scrape` and `map` target the self-hosted Firecrawl API with only the options this deployment serves, bounded to upstream v2.11.0's zod (scrape: `waitFor` ≤ 60000 ms and at most half of `timeout`, `timeout` ≥ 1000 ms, formats `markdown`/`html`/`rawHtml`/`links`/`images`, where any format beyond markdown returns the whole document as JSON; map: `limit` 1–100000, and `search` filters the ranked links client-side — case-insensitive, every whitespace-separated token must appear in the percent-decoded URL or title/description — widening the fetch window to `limit`×10 so the filtered list can still fill `limit`); `search` targets the local SearXNG JSON API (`localhost:24888`). Markdown scrapes of HTTP error pages end with a `[firecrawl status] HTTP <code>` note (beside the existing `[firecrawl warning]`). When a scrape yields no content (including non-markdown requests where Firecrawl only emits an empty shell/list alongside `metadata.error` or HTTP ≥ 400) or a map yields no links, the server resolves the host itself and reports `<tool>: <host> does not resolve (ENOTFOUND)` instead of Firecrawl's misleading private-address block or empty success; successful calls never trigger a lookup.
- **1:1 Lossless Search**: Every `firecrawl_search` parameter maps to exactly one SearXNG Search API parameter and keeps SearXNG's own meaning — `categories` and `engines` are both forwarded and unioned, explicit `time_range` is never dropped (news queries included), `language`/`pageno` are validated against what the instance accepts (`pt_BR` canonicalizes to `pt-BR`), and `timeout_limit` is bounded to the instance's `outgoing.max_request_timeout` window `(0, 15]`; `safesearch` is not a parameter at all — every request pins `safesearch=0` so filtering is always off regardless of instance defaults. Category and engine names come from the instance's own `GET /config` listing (retried briefly on cold connect failure while SearXNG starts, then cached with a 60s TTL and last-good fallback), which also fills the `categories` enum in `tools/list`. The same listing's per-engine `time_range_support`/`paging` flags drive one more rejection: SearXNG silently skips engines that cannot honour a `time_range` or `pageno > 1`, so a request whose explicit `engines` plus enabled `categories` engines (falling back to disabled members when an explicit category has no enabled engines) would all be skipped fails with the cause instead of an empty answer (never checked when the listing is unavailable, the query carries a single-`!` bang matching a listed engine, shortcut, or category, or neither list is given). `search` also sets `redirect: "manual"` and rejects `3xx` external-bang (`!!`) redirects instead of following them outside SearXNG/Tor. The response is SearXNG's JSON answer with `results` spread across engines — each engine keeps its top 10 hits, round-robin interleaved in first-appearance order so every engine reaches the head of the list and a high-volume engine (brave, duckduckgo) cannot drown out the rest; `answers`, `infoboxes`, `suggestions`, `corrections`, and `unresponsive_engines` pass through verbatim, and an envelope already within the cap is returned byte-identical — with a single retry only when the first answer carries no payload and every unresponsive engine failed transiently (a timeout, a CAPTCHA/429/403 block, a suspension, or a bad Tor circuit's proxy/connection/network/protocol error).
- **Canonical Tooling**: Natively advertises `firecrawl_search`, `firecrawl_scrape`, and `firecrawl_map` tools with clean, flat JSON schemas (every property a scalar or an array of scalars, no combinators; integral parameters typed `integer`) compatible with llama.cpp grammar compilers.
- **Cross-Agent Registration (`users/home/mcp.nix`)**: Declared once on `yifuwuqi` in Home Manager's `programs.mcp.servers.firecrawl` (emitting `~/.config/mcp/mcp.json`) and consumed declaratively via native `enableMcpIntegration` by OpenCode, Antigravity (`~/.gemini/config/mcp_config.json`), and Claude Code (`~/.claude/skills/claude-code-home-manager/.mcp.json`), plus `~/.cursor/mcp.json` linked directly to the generated `mcp.json` and the `mcp-manager` row of dsh's `~/.dsh/cordis.patch.yml` (`users/programs/deepseek-harness.nix`).

______________________________________________________________________

## 6. Key Source Files

- `modules/services/ai/llama-cpp.nix`
- `modules/services/ai/sd-cpp.nix`
- `modules/services/ai/models.nix`
- `modules/services/ai/sillytavern.nix`
- `modules/services/opencode.nix`
- `modules/services/dsh.nix`
- `users/home/mcp.nix`
- `users/programs/opencode.nix`
- `users/programs/deepseek-harness.nix`
- `packages/firecrawl-mcp/default.nix`
- `packages/firecrawl-mcp/firecrawl-mcp.ts`
- `hosts/yifuwuqi/services.nix`
- `hosts/yitaishi/services.nix`
