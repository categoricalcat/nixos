# orchestration

All agent sessions run on `yifuwuqi` (tools, `bash`, loopback `firecrawl`/`searxng`, `ai-ssh`, and Nix builds distributed to `yitaishi`). Each local `llama-cpp` router runs `--models-max 1` and `--parallel 1` (one active request slot per GPU) with asymmetric throughput:

- `local/ornith-1.5-9b-uncensored` — `yifuwuqi` Radeon 680M APU (`127.0.0.1:11436`, 64k context, 24/7; **slow UMA iGPU: ~125 tok/s prefill, ~8.5 tok/s decode — light work only**).
- `yitaishi/smaug-27b-uncensored` — `yitaishi` RX 7900 XTX (`100.69.0.4:11436`, 96k context, `xhigh` reasoning; **fast 24 GiB dGPU: ~850 tok/s prefill, ~31 tok/s decode**; powered off nightly).

## Cross-GPU subagent offload

- **`yifuwuqi` (`ornith`, `explore`, `research`, `provider = "local"`) is for light work only**: at ~125 tok/s prefill and ~8.5 tok/s decode on one `--parallel 1` slot, large prompts, multi-file sweeps, multi-step debugging, code edits, or long reasoning chains stall the session waiting many minutes to finish.
  - Delegate to `yifuwuqi` **only** small, tightly bounded tasks (1–3 tool calls, exact paths or narrow queries, short answers; use `quick` thoroughness for `explore`; in DSH pass `reasoning_effort = "off"` on `local/ornith-1.5-9b-uncensored` for simple lookups/commands).
  - Spawn **at most one** `yifuwuqi` subagent at a time: concurrent `local` subagents queue serially behind `--parallel 1` (and behind title/summary calls), multiplying wait time.
  - When running on `yitaishi/smaug-27b-uncensored` or `deepseek`, run direct file reads, `rg`/`fd` searches, multi-file analysis, architecture, and implementation in the parent turn rather than dumping heavy work onto `yifuwuqi`.
- **Never self-queue on the active local GPU**: spawning a subagent on the same local `llama-cpp` host serializes behind or blocks the parent turn's lone `--parallel 1` slot.
- **When running on `local/ornith-1.5-9b-uncensored` or `deepseek`**: offload heavy 96k-context reasoning, multi-file analysis, architecture design, or complex diff review to `yitaishi` (`smaug` in OpenCode; `subagent` with `provider = "yitaishi"`, `model = "smaug-27b-uncensored"` in DSH) when `yitaishi` is reachable.
- **`yitaishi` offline fallback**: if `yitaishi` (`100.69.0.4:11436`) fails to connect or times out, do not retry `yitaishi`; keep any fallback `local/ornith-1.5-9b-uncensored` subagent small and single-purpose so `yifuwuqi` never stalls.
