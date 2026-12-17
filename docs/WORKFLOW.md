# AI development workflow

## Project file roles

| File | Purpose |
| --- | --- |
| `AGENTS.md` | Durable instructions the coding agent loads automatically |
| `SPEC.md` | Product and technical requirements and acceptance criteria |
| `ROADMAP.md` | Ordered outcomes, dependencies, risks, and exit criteria |
| `TASKS.md` | Current actionable work and validated status |
| `.agents/skills/` | Reusable workflows Codex can invoke |
| `docs/` | Reference material loaded only when requested or linked |

## Complete lifecycle

1. Install this repository's global instructions, configuration, rules, and
   reusable skills.
2. Inspect the real repository, branch, worktree, architecture, runtime paths,
   and existing validation.
3. Put durable project conventions and boundaries in `AGENTS.md`.
4. Define observable requirements, non-goals, and acceptance criteria in
   `SPEC.md`.
5. Order outcomes, risks, exit criteria, and validation in `ROADMAP.md`.
6. Break the current phase into reviewable work in `TASKS.md`.
7. Use `$ai-project-manager` to produce a requirement-linked plan with automated
   and manual validation.
8. Stop for plan approval when the user reserved that checkpoint.
9. Implement one approved phase, run focused checks, and inspect the diff.
10. Run the complete local gate and update task status only after it passes.
11. Use `$pr-readiness` to run local review with the matching scope (preferring
    CodeRabbit CLI first, falling back to `agy` CLI / independent review
    subagent or `codex` CLI when CodeRabbit CLI is unavailable or explicitly
    rate-limited, out of credits, or capped):

    ```bash
    "/absolute/path/to/coderabbit" review --agent --uncommitted
    "/absolute/path/to/coderabbit" review --agent --base <target-branch>
    "/absolute/path/to/coderabbit" review --agent --committed --base-commit <parent-sha>
    ```

    Or with `codex` CLI when using the fallback:

    ```bash
    codex review --uncommitted
    codex review --base <target-branch>
    codex review --commit <sha>
    ```

    Choose uncommitted work, a branch against its actual target, or a commit
    range/single commit (noting CodeRabbit's `--base-commit` compares against
    that base, so single-commit review checks out `<sha>` against `<parent-sha>`
    with `--committed`). Cover both committed and uncommitted work when the
    request includes both. Requesting a full **"review loop"** runs the
    end-to-end cycle: loop local validation and local review until clean first,
    then (when authorized to commit, push, and open/update the PR) submit to
    hosted, wait for hosted CI and hosted review on the pushed SHA (preferring
    `scripts/pr-wait.py` from the `pr-readiness` skill directory when Python
    and `gh` are available), fix verified `blocker` and `should` findings (avoiding nit
    churn and scope creep, and re-running local review before pushing), apply
    the WIP-on-pushback guard if the user questions an open PR, and stop only
    when clean and approved.

12. Verify every finding against the current diff. Fix only actionable defects,
    rerun affected validation, and repeat review of the affected scope until no
    actionable findings remain. Document verified false positives without
    changing correct code. A review-mode agent or reviewer reports findings
    directly and must not launch another nested review.
13. Commit validated, task-owned batches as work progresses under the global
    standing authorization. Push and open a ready-for-review pull request
    only when authorized. Create or leave a draft only when the user explicitly
    requests one or when applying the WIP-on-pushback guard after user pushback
    on an already-open PR. If known gates remain, stop before opening the pull
    request and report the blockers.
14. Require CI validation, applicable security checks, and a fresh independent
    review on the latest commit (plus one completed local review loop using the
    reviewer selected in step 11 when a supported local review CLI is
    available; if none is available locally, document the skipped local review
    in the PR evidence and rely on the independent PR review before merge).
15. Fix or (when authorized for remote comments) explain every review item,
    resolve completed threads when authorized, and repeat the checks after every
    push.
16. Complete and document required manual testing on the real target
    environment.
17. Merge only after the final diff, planning documents, CI, security checks,
    reviews, threads, and manual tests are clean.

## Security baseline

Establish the security checks that apply to the repository instead of adding
irrelevant gates:

- Enable secret scanning and push protection where available.
- Configure Dependabot for every package ecosystem and GitHub Actions.
- Run dependency review when dependency manifests can change.
- Configure CodeQL for every language in the repository that CodeQL supports.
- Document accepted exceptions with a reason, owner, and review date.

## Required pull request evidence

Record the problem, approach, important decisions, exact automated checks,
manual tests, screenshots for visible changes, limitations, skipped validation,
and follow-up work.

## Documentation rule

Do not rely on a coding agent discovering arbitrary documents by filename.
Reference supporting documents from `AGENTS.md`, a selected skill, or the task
prompt. Keep the specification, roadmap, tasks, and implementation synchronized
when requirements or architecture change.
