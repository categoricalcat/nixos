# Per-user DSH and OpenCode workspaces

Status: Both hosts evaluate. DSH first-time browser access needs review before rollout.

## Objective

Restore access to projects on yifuwuqi by running each agent under the selected Linux account.

## Current state

The previous configuration runs both agents under dedicated service accounts.
The draft replaces those units and removes the DSH ingress patch. No host has been activated.
The user requested file edits ahead of native authentication testing.

| Entry URL                  | yi workspace                  | workd workspace                  |
| -------------------------- | ----------------------------- | -------------------------------- |
| https://dsh.aset.love      | dsh-yi.aset.love (24011)      | dsh-workd.aset.love (24014)      |
| https://opencode.aset.love | opencode-yi.aset.love (24010) | opencode-workd.aset.love (24013) |

Ports are loopback listeners on yifuwuqi. Both public entry URLs show a workspace picker.
Offline flake evaluation resolved both system derivations, four service identities,
home paths, slices and Firecrawl logins. All six edge routes use Authelia and
the local routes check the forwarded identity. Runtime behavior is unverified.

DSH 0.3.0-rc.4 checks a launch token or an admitted browser cookie before
serving the UI (`packages/host/authentication-token/src/browser-auth.ts`,
lines 411–430 and 527–539). The picker links carry neither a launch token nor
a pairing mechanism. An unpaired browser will receive an unauthorized response.
OpenCode 2.6.7 recognizes `OPENCODE_PASSWORD` in `packages/cli/src/env.ts`, lines 10–11.

## Decisions

Keep yi as the sole Authelia login with 2FA. Let yi select yi or workd after login.
Keep the workd login separate from OpenCode. Preserve entry URLs and use separate workspace
hostnames under the wildcard certificate. Selecting a workspace grants command
execution as that account, including access to writable startup files.
Preserve SSH restrictions and old service homes. Start with fresh private sessions.

## Phases

- [x] (AI) Inspect the checkout's DSH patch and OpenCode ingress authentication.
- [ ] (AI) Verify locked sources for pairing, session storage, proxy support and native authentication.
- [ ] (AI) Test native HTTPS and WebSocket authentication in isolation. Verify DNS, certificate coverage and free loopback ports.
- [x] (AI) Declare the workspace registry and normal-user assertions. Derive homes and primary groups from the accounts.
- [x] (AI) Define four services, shared per-app memory limits and per-user Home Manager configuration. Exclude yi's provider credentials from workd.
- [x] (AI) Remove the DSH authentication patch and ingress credential machinery. Update Firecrawl peer mappings and restart triggers.
- [x] (AI) Generate nginx routes on both hosts. Update dashboard monitors, eval contracts and confinement probes.
- [x] (AI) Parse, format and lint the edited Nix files. Evaluate the address registry and proxy generator in isolation.
- [x] (AI) Evaluate both host derivations and check workspace identities and routes in the flake configuration.
- [ ] (User) Review native authentication findings before rollout.
- [x] (AI) Generate the workd OpenCode backend credential once per boot on yifuwuqi. Keep `passwords/opencode` for yi.
- [ ] (User) Provision the `passwords/workd` login hash with `mk-passwd workd` if missing.
- [ ] (AI) Run pre-commit checks, evaluate both hosts and inspect rendered units, nginx and Authelia policies.
- [ ] (AI) Test home and project access, session separation across switches, logout and reconnect, persistence after restart and SSH restrictions in a VM. Reject forged or missing identity, unknown workspaces and unauthenticated backend requests.

## Rollout order

- [ ] (User) Review and deploy yifuwuqi then yirukou. Keep routes closed until both are ready.
- [ ] (User) Test both workspaces in both applications.
- [ ] (AI) Verify observations and retain offline rollback state.
- [ ] (User) Complete final review, staging and commit.

## Open questions

How should the operator complete the native DSH launch-token exchange for each new browser without exposing credentials in the picker or proxy logs?
Check whether the existing interactive profiles contain sessions before deployment. No shared history is imported.
