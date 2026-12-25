## Pre-commit, QA and verification

Load this skill for the checks, QA and verify procedure.

- Check formatting, syntax, lint and dead code non-destructively; evaluate, compile or type-check and test the change. Use narrow checks unless build/lock files, new targets, shared contracts or multiple consumers warrant broader gates.
- Prefer this repository's existing gates. For domain-specific checks, load the matching task skill. Do not run a full-repository check for a narrow change.
- Evidence ladder: formatted and linted; evaluated or type-checked; built when the change alters a compiled artifact; runtime only when that behavior is in scope. Name the commands run, the level reached, and what remains unverified.
- In Git, audit `git status` and `git diff`. Leave no untracked work or unrelated edits of yours.
- In read-only reviews, use only permitted read tools and report unrun checks.
- Give commands, results, gaps and the user's exact next command.
