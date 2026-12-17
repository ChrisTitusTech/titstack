# Repository instructions

## Scope

This repository is the source of truth for Titus's portable Antigravity and
Codex configuration, reusable skills, and durable coding-agent instructions. The root
`AGENTS.md` is the project maintenance file and follows the AGENTS.md convention
for tools that load it automatically.

## Operating principles

- Working code only. Plausibility is not correctness; verify before reporting
  done.
- Never fabricate file paths, APIs, commit hashes, command output, or test
  results. Read the file, run the command, or say what is unknown.
- Say when a premise appears wrong before implementing around it.
- Ask before proceeding only when a request has multiple plausible
  interpretations and the choice materially affects the result.
- Touch only what the task requires. Avoid drive-by refactors, formatting, or
  cleanup.
- Keep communication direct and concise. Skip flattery, filler, ceremonial
  openings, and emoji.

## Command execution

- Prefer running code, tests, linters, and type checks over guessing.
- Read complete errors, logs, and stack traces before fixing them.

## Before editing

- State the plan or success criteria before editing. For non-trivial work,
  include the verification you expect to run.
- Read the files you will touch and the nearby callers, consumers, or docs that
  define their behavior.
- Match existing project patterns, naming, layout, and style even if a different
  approach would be appealing in a new project.
- Resolve ambiguity by reading code or running commands when practical; surface
  assumptions out loud when they affect the result.

## Editing

- Keep credentials, tokens, sessions, history, caches, logs, and runtime
  databases out of this repository.
- Put reusable workflows in `.agents/skills/<name>/SKILL.md`.
- Put portable Antigravity defaults in `antigravity-home/`.
- Put portable Codex user configuration and shared global instructions in `codex-home/`.
- Put project maintenance instructions in this file.
- Do not assume files in `docs/` are loaded automatically.
- Use the minimum code or documentation change that solves the stated problem.
- Do not add speculative features, abstractions, configurability, or hooks.
- Do clean up orphans created by your own change, such as unused imports or
  obsolete helper functions.
- Do not delete pre-existing dead code unless asked; mention it in the summary
  if it matters.

## Documentation routing

Read only the documents needed for the task:

- `SPEC.md` for product requirements, boundaries, and acceptance criteria.
- `ROADMAP.md` for ordered outcomes, risks, and phase exit criteria.
- `TASKS.md` for the current phase, validation status, and remaining work.
- `docs/CODEX_LAYOUT.md` for Codex discovery and installation boundaries.
- `docs/SKILLS.md` when creating or changing skills.
- `docs/ASTRA.md` when changing model defaults or auditing agent efficiency.
- `docs/WORKFLOW.md` when changing the repository development workflow.

## Verification

- Run the smallest meaningful verification during iteration and the requested or
  relevant final verification before reporting done.
- If verification fails, fix the cause instead of weakening the check.
- For UI or visual changes, verify visually with screenshots or equivalent
  rendered output.
- Run `./scripts/validate.sh` on Linux/macOS or `./scripts/validate.ps1` on
  Windows after changing configuration, skills, install scripts, or repository
  layout.
- Run `./scripts/test-install.sh` directly when diagnosing Linux or macOS
  installer behavior. Windows installer behavior is covered by
  `./scripts/test-install.ps1` (and `./scripts/validate.ps1 -RequireSymlinks`
  in CI).
- After the complete local gate passes for a non-trivial change, run local
  review (`coderabbit` CLI first when installed, verifying `authenticated: true`
  and treating unauthenticated status or auth errors as a readiness blocker;
  falling back to `agy` CLI / independent review subagent or `codex` CLI with
  the matching scope only when `coderabbit` CLI is not installed or explicitly
  reports rate limiting, exhausted quota, out of credits, or a review cap). Verify every
  finding against the current diff, fix only actionable defects, rerun affected
  validation, and repeat the review until no actionable findings remain.
- When the active task is itself a code review, inspect the changes and report
  findings directly. Never invoke a nested review from review mode.
- When a selected local review CLI fails (other than an explicit rate-limit or
  credit-cap fallback), treat it as an explicit readiness blocker. When no
  supported local review CLI is available, run an independent review subagent
  when available, record the skipped local review CLI in the pull request
  evidence, and complete an independent review on the pull request before
  merge.

## Maintenance

- Keep this file short enough to follow. Add rules only when they prevent a real
  repeat mistake or document durable project behavior.
- Route corrections to the narrowest durable scope: cross-repository behavior
  belongs in `codex-home/AGENTS.md`, reusable workflows belong in a skill, and
  project-specific behavior belongs in that project's `AGENTS.md` or
  specification. Do not duplicate the same rule across scopes.
- When the user corrects an approach, tighten the relevant rule instead of
  appending a vague warning.
