# Project Agent Instructions (AGENTS.md)

## Global Governance & Review Routing

- Follow global `~/.gemini/config/GEMINI.md`, Superpowers workflows (`brainstorming` -> `writing-plans` -> TDD -> `verification-before-completion`), and `~/.gemini/config/skills/review-routing/` (v1.7.0 via OMP).
- Mandatory independent review gates (**Spec**, **Plan**, and **Pre-PR** using the configured risk tier) are recorded directly in approved design/plan docs or the PR description tied to the reviewed commit SHA (`FINAL_SHA`).
- At merge time, the repository owner must verify expected head equality (`gh pr merge <PR> --match-head-commit <FINAL_SHA>` or GitHub REST merge API `"sha": "<FINAL_SHA>"`). If the PR head changes after review, obtain fresh independent Pre-PR review and CI before merging.

## Project-Specific Invariants

1. **Module / Phase Acceptance Checklist**: Every module or phase delivery must include a non-coder-executable acceptance checklist (Chinese; concrete steps, expected observations, and pass/fail criteria).
2. **Destructive & Memory Cleanup Confirmation**: Memory cleanup or destructive operations require explicit user checkpoint confirmation before execution.
3. **3-Hat PR Signoff**: Follow `.github/PULL_REQUEST_TEMPLATE.md` and `docs/governance/signing-rules.md` for Backend / iOS / Data hat review signoff and acceptance output.
4. **Local Secret Backstop (`.claude/`)**: Retain `.claude/hooks/guard-env-read.sh` and `.claude/settings.json` secret/destructive guardrails for Claude Code sessions; never commit `.claude/state/`.
5. **Frozen Technical Contracts**: Keep `docs/governance/m01-schema-versioning-contract.md`, `docs/governance/m04-apperror-translation-gate.md`, `docs/governance/m05-concurrency-contract.md`, and `docs/governance/2026-*` historical records intact. Generic procedural review-tool references inside frozen milestone documents are superseded by this file and global `review-routing`.

## Required CI Checks on `main` (Ruleset `15660830`)

- `Mac Catalyst build-for-testing on macos-15` (`.github/workflows/catalyst-build.yml`)
- `iOS app build-for-running on macos-15` (`.github/workflows/app-build.yml`)
- `backend pytest (full suite)` (`.github/workflows/backend-tests.yml`)
- `codeowners-config-check` (`.github/workflows/codeowners-config-check.yml`)

Additional smoke checks (`schema-smoke.yml`, `openapi-smoke.yml`, `swift-contracts-smoke.yml`) and standalone acceptance scripts (`scripts/acceptance/plan_*.sh`) cover database schemas, OpenAPI invariants, Swift contracts, and UI/engine modules.
