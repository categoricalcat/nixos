# Managed login passwords

Status: Implemented. Isolated module evaluation and dummy tests passed. Git registration, full flake checks, build and live rollout pending.

## Objective

Rotate one login password at a time with `mk-passwd USER`, then apply pending changes together on each host.

## Current state

Mutable users retain existing hashes. SOPS supplies yi on hosts with an identity. Client root uses a local seed.

## Decisions

Keep mutable users. Manage yi on SOPS hosts and root only on yitaishi and yixiaoqing. Respect the shared and local ciphertext boundary.

## Phases

- [x] (AI) Package the interactive helper and test dummy input.
- [x] (AI) Wire activation and verify account selection, rendering and behavior with dummy data.
- [ ] (AI) Verify the full flake and build after Git registration and store access are available.
- [ ] (User) Seed and sync encrypted entries before switching.
- [ ] (User) Verify login and elevation after switching each host.

## Rollout order

Keep a root session open. Prepare both client files independently. Check one client before continuing to the other client and servers.

## Open questions

None.
