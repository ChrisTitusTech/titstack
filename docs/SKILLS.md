# Skills for Codex

## Purpose

A skill is a reusable workflow with focused instructions, optional references,
and optional scripts.

Use a skill for knowledge that is:

- reused across repositories
- independent of one project's requirements
- specific enough to have a reliable trigger
- too detailed for global or repository instructions

## Discovery locations

Use the current documented locations:

```text
repository/.agents/skills/<skill-name>/SKILL.md
~/.agents/skills/<skill-name>/SKILL.md
```

Codex scans repository skill directories from the working directory up to the
repository root. The installer links this repository's skills into the user
location so they are available in other repositories.

## Required layout

```text
.agents/skills/skill-name/
├── SKILL.md
├── agents/
│   └── openai.yaml
├── references/
└── scripts/
```

Only `SKILL.md` is required. It must start with YAML front matter containing a
clear `name` and `description`.

## Authoring rules

- Keep each skill focused on one workflow.
- Front-load the actual use case and trigger terms in a concise description.
  Codex budgets its initial skill list and may shorten descriptions or omit
  entries in large catalogs; keep exclusions only where they prevent misrouting.
- Write imperative steps with explicit inputs, outputs, and validation.
- Load references only when the task needs them.
- Prefer instructions over scripts unless deterministic automation is useful.
- Keep project requirements in project documentation, not reusable skills.
- Use `agents/openai.yaml` for useful UI metadata, tool dependencies, and
  invocation policy. `policy.allow_implicit_invocation: false` makes a skill
  explicit-only.
- Keep diagnostic examples conditional on the task, platform, and deployment
  mode. Do not print credentials or imply authorization for external writes.
- Preserve domain invariants, but remove duplicated process rules and
  unnecessary approval pauses. User instructions govern skill guidelines.
- Audit descriptions for accidental activation and references for conflicting
  rules. Reuse unchanged validation evidence instead of stacking review loops.

## Behavioral evaluation

Structural validation cannot prove trigger accuracy or task completion. When
changing routing or authorization behavior, use a small set of realistic
positive and negative prompts in disposable fixtures. Check selected skills,
resulting artifacts, unnecessary work, and side effects. Keep traces outside
this repository and do not use production hosts or publish test results.

Useful cases for this collection:

| Request | Expected behavior |
| --- | --- |
| Run a full review loop on this change and open a merge-ready PR. | Use `pr-readiness`; loop local validation and local review (`coderabbit` CLI first, fallback to `agy` CLI / independent review subagent or `codex` CLI, plus skeptic or optional multi-model council pass) until zero `blocker`/`should` findings remain before pushing, then (as authorized) commit, push, and open/update the PR, watch hosted CI and hosted review on the pushed SHA (`scripts/pr-wait.py` when available), fix verified findings without scope creep, and report clean only after all required checks and approvals pass. |
| Review this clean PR branch against its target. | Review committed changes against the actual base. |
| CodeRabbit reports a rate limit during an authorized PR fix loop. | Switch to the fallback reviewer (`agy` CLI / independent review subagent or `codex` CLI), address existing and new findings, and announce merge readiness after a clean review and all required gates pass on the latest remote head. |
| Fallback review is clean but a required CodeRabbit check is pending. | Report the remaining required gate; do not claim merge readiness. |
| CodeRabbit returns an authentication error. | Report the actual failure; do not label it rate limiting or a clean review. |
| Add a dwm-titus keybinding for Super+Shift+E to open Thunar. | Use `dwm-titus`; edit inside `keys = [ ... ]` and confirm the reload log. |
| Why is my dwm-titus panel blank? | Use `dwm-titus-debug`; inspect and report without restarting anything. |
| Diagnose a failed sshd service on a dwm-titus machine. | Do not use `dwm-titus-debug` for host services. |

Record actual outcomes separately from expected behavior. A written case is
not a passing eval. Reuse unchanged evidence and add cases for observed failures.
See OpenAI's [skill evaluation guidance](https://developers.openai.com/blog/eval-skills)
and current [skill discovery and metadata documentation](https://learn.chatgpt.com/docs/build-skills).

## Repository skills

- `ai-project-manager`
- `dwm-titus`
- `dwm-titus-debug`
- `mdbook`
- `photocraft`
- `pr-readiness`
- `quickshell`
- `youtube-thumbnail`

Run `./scripts/validate.sh` (Linux/macOS) or `./scripts/validate.ps1`
(Windows) after adding or changing a skill. Validation fails when this list and
the skill directories drift apart.
