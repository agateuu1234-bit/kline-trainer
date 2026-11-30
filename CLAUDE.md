# CLAUDE.md

See `AGENTS.md` for project-specific invariants, required CI checks, and global governance pointers.

## Core Working Guidelines

1. **Think Before Coding**: State assumptions and tradeoffs explicitly; ask before guessing on ambiguous requirements.
2. **Simplicity First**: Write the minimum code that solves the request; avoid speculative abstractions and unnecessary complexity.
3. **Surgical Changes**: Keep diffs tightly scoped to the task; clean up only orphans introduced by your changes.
4. **Goal-Driven Execution**: Define verifiable acceptance criteria and verify changes with targeted tests before claiming completion.

## Project-Specific Invariants (Summary)

- Governance, workflow stages, and independent AI reviews (Spec / Plan / Pre-PR via OMP) are governed globally by `~/.gemini/config/GEMINI.md`, Superpowers, and `~/.gemini/config/skills/review-routing/` (v1.7.0).
- Every module or phase delivery must include a non-coder-executable acceptance checklist (Chinese; concrete actions, expected results, pass/fail criteria).
- Memory cleanup and destructive actions require explicit user checkpoint confirmation.
- Follow `docs/governance/signing-rules.md` and `.github/PULL_REQUEST_TEMPLATE.md` for PR hat signoff and owner-executed atomic `--match-head-commit` merges against `FINAL_SHA`.
- Historical frozen contracts (`docs/governance/m01-*`, `m04-*`, `m05-*`) and dated ledgers (`docs/governance/2026-*`) are preserved; any legacy procedural review terminology inside frozen docs is superseded by `AGENTS.md`.
