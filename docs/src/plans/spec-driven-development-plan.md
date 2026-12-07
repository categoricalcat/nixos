# Spec-driven development for the NixOS fleet

Status: Active — Phase 1 done 2026-12-06: the durable rationale for interface-level listener exceptions and the SSH recovery lane lives in [Sysctl and Firewall](../networking/sysctl-firewall.md) under the stable heading `Interface-Level Listener Exceptions`; `listener-exposure` and the `mtls` `peerPorts` comment reference the policy by name and no retired-plan numbering survives in the tree. Phases 2–3 wait on the ingress refactor pilot.

## Objective

Make consequential changes reviewable against written acceptance criteria and reproducible checks. Preserve the rationale for fleet-wide policies after their rollout plans are retired.

## Current state

- [The etiquette policy](../../../modules/services/ai/policies/etiquette/body.md) retires completed plans. The `listener-exposure` policy in [the flake checks](../../../nix/checks.nix) still refers to Decisions 6 and 11 from the mTLS plan retired in `8d9a584`. The check survived; its references did not.
- [The flake](../../../flake.nix) already supplies eval contracts, sandbox checks, and NixOS VM tests. [The CI job set](../../../nix/ci.nix) includes these checks; [Forgejo CI](../../../.forgejo/workflows/ci.yml) runs on pushes to `main` and `develop` and on manual dispatch. This is not a pre-merge gate.
- [The ingress refactor plan](ingress-module-plan.md) already names both affected hosts, the rendered-config baseline, and the checks that must pass. It is a useful pilot because route regressions can pass individual policy checks, while a rendered-config comparison can detect deletions.

## Decisions

- **Keep the native stack.** Use Markdown for intent and Nix checks for enforcement. Do not migrate to a spec framework or add a requirements database, CI workflow, or external dependency for this pilot.
- **Keep three things distinct.** Plans define scope and acceptance criteria for a change; durable decisions explain why a policy exists; contracts and tests show what is enforced. Keep decisions in the owning docs page under stable headings. Use a standalone architecture decision record only when there is no clear owner in the existing docs. Link by descriptive name or heading, not by a retired plan's decision numbers.
- **Specify observable behavior before implementation.** For changes to shared modules, fleet policy, or stateful rollouts, name the affected hosts or users, what changes and what stays compatible, and the check or observation for each consequential criterion. Routine fixes can use a focused regression test and a short description without a separate plan.
- **Match evidence to the claim.** Use eval contracts for resolved options; build or inspect generated artifacts for rendering; use sandbox or VM tests for service behavior; record live verification separately when the acceptance criterion depends on a deployed host. Derive expected behavior from the requirement or a captured baseline, not the generator under test. Run the new check against the old behavior when it should fail; for equivalence refactors, capture a green baseline and show that a controlled regression fails.

## Phases

### 1. Recover durable rationale

- [x] (AI) Read Decisions 6 and 11 from `git show 8d9a584^:docs/src/plans/inter-host-mtls-plan.md` and reconcile them with current declarations. In [Sysctl and Firewall](../networking/sysctl-firewall.md), explain why interface-level listener exceptions are explicit and why direct SSH remains a recovery path independent of nginx. Point `listener-exposure` at that section and remove the stale decision-number references. Keep exception rows and predicates unchanged; do not copy the port table into prose. Gate: no old references in `listener-exposure`, and the contracts, docs build, and offline links pass:

  ```sh
  nix build --no-link .#checks.x86_64-linux.{contracts,docs,docs-links}
  ```

  Done 2026-12-06: Decisions 6 and 11 recovered from `8d9a584^:docs/src/plans/inter-host-mtls-plan.md` and reconciled with the live declarations — no contradictions (24212 still the recovery lane on both hosts, 3000/6006 still the recorded `workd` exception, exception rows and predicates unchanged). New `## Interface-Level Listener Exceptions` section in sysctl-firewall.md explains why exceptions are explicit (hand-written closed list vs a derived restatement; both failure directions; trusted-interface port lists enforce nothing) and why direct SSH stays independent of nginx and the mTLS material (`mtls-pki-generate` rides SSH). The `listener-exposure` comment points at the section by name; the two `(Decision 6)` and two `Phase 6a residue` row reasons were rewritten descriptively; the table was not copied into prose. The same cleanup removed the stray `Decision 6` reference in `modules/services/mtls/default.nix`'s `peerPorts` comment (outside `listener-exposure`, same decay). Gate green: `nix fmt -- --fail-on-change` (0 changed), `nix build --no-link .#checks.x86_64-linux.{contracts,docs,docs-links}` — contracts passes fresh eval with the edited table (its drv args are only the pass lines, so its out path is unchanged when the pass set is), docs build and docs-links rebuilt clean, and `rg 'Decision 6|Decision 11|Phase 6a residue'` is clean across `nix/`, `modules/`, `docs/src/networking/`.

### 2. Pilot on the ingress refactor

- [ ] (AI) When running the [ingress refactor](ingress-module-plan.md), use it as the sole pilot; this plan does not authorize or reschedule the refactor. Before implementation, link acceptance criteria to its existing gates: byte-identical rendered nginx configs on both hosts, unchanged auth and listener policy, and a passing HTTP-only recovery fixture. Use a temporary local comparison with one route omitted to verify that the rendered-config gate detects deletions. Gate: record the expected failure and the final passing comparisons and targeted checks in the ingress work. No live changes are needed for this evidence.

### 3. Keep the workflow that helped

- [ ] (AI) Record the short spec → check → implementation → evidence workflow in the canonical project guidance using the pilot as an example. Add a task-specific `spec-driven-development` skill to [the policy index](../../../users/home/ai-policies.nix) only if the workflow needs more detail than a short project rule; keep one canonical set of instructions. Gate: a fresh reader can trace the pilot from acceptance criterion to result and find the durable policy after the plan is removed. Retire this plan once the gates pass.

## Rollout order

Recover the two decisions first. Run the pilot when the ingress work starts. Use its result to decide how much guidance to keep. No production rollout or changes to CI triggers are part of this plan.

## Open questions

- Does a second change expose recurring gaps in traceability or check selection? Revisit automation only if the pilot and a follow-up show a gap that links and existing checks cannot cover.
