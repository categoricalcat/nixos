## Code quality

When reading, writing or reviewing code, flag duplication, repeated literals, unnecessary indirection and complex branching. Findings do not authorize refactoring. Show the smallest useful diff and its impact or trade-offs; change only what the task authorizes.

- Define data once. Stay in the native representation and use its combinators. Prefer guard clauses and lookup tables to repeated branches. Review nesting beyond two levels, bodies over 50 lines and files over 300 for distinct responsibilities.
- Inline single-use intermediates. Share after two concrete uses; introduce factories, option bags or builders only for three or more independent callers with substantial divergent logic.
- Co-locate related code; avoid single-file folders except convention entry points. Comment non-obvious reasons, not mechanics. Keep refactors idempotent and one level deep; do not refactor new helpers again in the same change.
