# Managed login passwords

Status: Implemented. Registry (`secrets/passwords.nix`) drives the helper, the sops manifest and the eval contract. Isolated module evaluation and dummy tests passed. Git registration, full flake checks, build and live rollout pending.

## Objective

Rotate one login password at a time with `mk-passwd USER`, then apply pending changes together on each host.

## Current state

Mutable users retain existing hashes. SOPS supplies yi, workd and client root.
Client root uses a local seed.

## Decisions

Keep mutable users. `secrets/passwords.nix` is the only account list: `logins`
selects which hosts apply a hash, `generated` names SOPS-backed service
credentials. Manage yi on SOPS hosts, workd on the hosts that run its
workspace, and root only on yitaishi and yixiaoqing. Respect the shared and
local ciphertext boundary. Mint generated credentials instead of prompting,
because the ingress presents them and nobody types them.

## Phases

- [x] (AI) Package the interactive helper and test dummy input.
- [x] (AI) Wire activation and verify account selection, rendering and behavior with dummy data.
- [x] (AI) Replace the hardcoded account list with the registry and derive the sops manifest, mk-passwd arguments and eval contract from it; add workd and its opencode credential.
- [ ] (AI) Verify the full flake and build after Git registration and store access are available.
- [ ] (User) Seed and sync encrypted entries before switching (`mk-passwd workd` plus any existing entries).
- [ ] (User) Verify login and elevation after switching each host.

## Rollout order

Keep a root session open. Prepare both client files independently. Check one client before continuing to the other client and servers.

## Open questions

None.
