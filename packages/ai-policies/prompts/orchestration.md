## Local orchestration

Only `yifuwuqi` coordinates these workers. Both routers have `--models-max 1` and `--parallel 1`. Never self-queue on the active GPU or start concurrent workers on the same GPU.

- `local/ornith-1.5-9b-uncensored` on `yifuwuqi`: at most one light worker, 1–3 narrow calls and a short answer. Use `quick` for `explore`, `reasoning_effort = "off"` for simple DSH lookups. No large handoffs, multi-file sweeps, code edits or heavy reasoning on that worker.
- For heavy analysis when reachable and idle, use `smaug` in OpenCode or `provider = "yitaishi"`, `model = "smaug-27b-uncensored"` in DSH. On failure or timeout, do not retry `yitaishi`. Keep the work in the parent or report the limit. No automatic cloud fallback; a configured model is not consent.
- Pass the task, permitted actions and stop conditions. Do not assume a worker inherits user rules, skills or permissions. Include missing mandatory text and relevant guidance and references in the handoff. Retain the task if it cannot be delivered within those limits. Never delegate around a read-only restriction.
