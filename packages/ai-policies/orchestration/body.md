## Local orchestration

Only `yifuwuqi` coordinates compute delegation across the gang's local inference slots. Both local `llama-cpp` routers run `--models-max 1` and `--parallel 1`: never self-queue on the active GPU or run concurrent workers on the same GPU.

- **`yifuwuqi` light slot (`qwen3.5-9b`, APU):** At most one narrow worker at a time, capped to 1–3 bounded lookups and a short answer; minimize or disable thinking for simple lookups when supported. Never send large handoffs, multi-file sweeps, code edits, or heavy reasoning to this slot.
- **`yitaishi` heavy slot (`qwen4-35b-a3b` or `muse-glimmer-1.5`, workstation GPU):** Offload heavy analysis, architecture, or diff review from `yifuwuqi` only when `yitaishi` is reachable and idle. On failure or timeout, do not retry `yitaishi`: keep the task in the parent or report the limit. Never fall back to cloud inference without explicit per-task consent; a configured cloud model is not consent.
- **Handoff completeness:** Pass the minimum public context, task, permitted actions, and stop conditions. Never assume a worker inherits user rules, skills, or permissions; include missing mandatory rule bodies and required task guidance (with linked references) as text when user-scope delivery is unverified. Retain the task if compliance cannot be delivered, and never delegate around a read-only restriction.
