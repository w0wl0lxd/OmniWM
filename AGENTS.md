# OmniWM Agent Instructions

Repo-level workflow rules for coding agents working in `OmniWM`.

## 1. Commit hygiene

- Keep the commit subject at or under 72 characters.
- Wrap commit body prose lines at 72 characters (blank line 2 between subject and body).
- Upstream `OmniWM` uses concise imperative subjects on `main` (e.g., `Clear the resize rejections only when there are any`); on fork release branches such as `w0w/20261210-1-release`, follow the branch or PR convention (including Conventional Commits when requested).
- Run `git log -1` before pushing to confirm the subject, body wrapping, and author metadata.

## 2. Fast local verification (no local Swift builds in subagents)

- Run `make pre-push` (alias: `make pre-push-gate`) before pushing. It runs only fast local checks: commit-wrap lint, `shellcheck` on touched shell scripts (diffed against `origin/w0w/20261210-1-release`, `upstream/main`, or `origin/main` when installed), and both `Tests/DevToolingTests` and `Tests/KittyControlTests`.
- Install repository hooks once per clone/worktree with `make hooks` (enables `.githooks/pre-commit` and `.githooks/pre-push`).
- Never run full `swift build`, `swift test`, or `Scripts/arc-audit.sh` inside subagents when GitHub Actions CI covers them. macOS Swift builds and full test shards are slow and belong on CI (`Verify` and `Tests` jobs in `.github/workflows/ci.yml`).
- For Python or shell tooling edits, run targeted checks (`shellcheck -x`, `ruff check`, `python3 -m unittest discover -s Tests/DevToolingTests`, and `python3 -m unittest discover -s Tests/KittyControlTests`).

## 3. Zero in-subagent CI polling

- Do not poll GitHub Actions runs inside a subagent on macOS runners.
- After pushing or updating a PR, record the pushed SHA / waiting-on-CI state and exit cleanly so the orchestrator can collect CI status later.

## 4. Narrow PR batching

- Keep batches narrow: 1–2 focused PRs at a time.
- Do not mix unrelated refactors, workflow gating changes, or speculative cleanups into a targeted fix PR.
- Preserve `.github/workflows/ci.yml` caching and `Verify` gating invariants enforced by `Tests/DevToolingTests/test_ci_workflows.py`.
