# titstack specification

## Problem

Codex installations mix portable configuration with credentials, sessions,
caches, and other machine-local state. Coding agents also need consistent
instructions and reusable workflows without replacing project-specific
requirements.

## Users

The primary user is a developer who works across Linux, macOS, and Windows and
wants the same safe Codex baseline in multiple repositories.

## Required behavior

- Detect whether the Antigravity CLI (`agy`) and Antigravity Desktop App are
  installed during Antigravity installation, and install any missing binary
  automatically from the official Antigravity distribution (respecting
  `--dry-run` / `-DryRun` and skipping on `--codex` / `-Codex` installs).
- Install global agent instructions, Antigravity defaults (`Gemini 4 Neon
  (Medium)`, Turbo/allow-all access with matching shared
  `globalPermissionGrants` allow/deny guards in `antigravity-home/config.json`,
  and default Antigravity plugins listed in `antigravity-home/plugins.txt` when
  absent, including Linux `.desktop` `--remote-debugging-port=0` provisioning
  and `node` runtime checks/Homebrew install for `usage-monitor`), Codex
  configuration, rules, local-model profiles, and reusable skills from this
  repository, with optional single-tool targeting (`--antigravity` / `--codex`,
  `-Antigravity` / `-Codex`).
- Optionally install an explicit list of recommended Codex plugins from
  configured marketplaces.
- Trust the current user's `~/github` directory and every Git worktree
  discovered recursively beneath it when initializing an absent config
  (`~/.codex/config.toml` or `~/.gemini/antigravity-cli/settings.json`).
- Preserve existing `config.toml`, `antigravity-cli/settings.json`, and
  `config/config.json` files and links to files without rewriting personal
  settings, comments, or trust decisions. Reject invalid target types before
  changing managed files.
- Preview installation without changing the target system.
- Preserve existing managed targets in timestamped backups before replacement.
- Leave credentials, sessions, history, caches, existing plugin installations,
  and runtime databases untouched; Codex plugins are installed only when
  explicitly requested via `--plugins` / `-Plugins`.
- Support repeated installation without replacing already-correct links.
- Provide project-planning templates and separate planning from pull-request
  readiness.
- Run local review (`coderabbit` CLI first when installed, falling back to
  `agy` CLI / independent review subagent or `codex` CLI when unavailable or
  rate-limited, out of credits, or capped) with the scope matching uncommitted
  work, a branch, or a commit, with affected validation and review repeated
  after actionable fixes.
- Commit validated task-owned changes in coherent batches under standing local
  authorization; require separate authorization for publication actions.
- Validate repository structure, configuration syntax, skill metadata,
  documentation consistency, and installer behavior.
- Run Linux, macOS, and Windows validation for pull requests and default-branch
  pushes.

## Architecture

- `antigravity-home/` contains portable defaults installed into `GEMINI_HOME`
  (`antigravity-cli/settings.json` and `config/config.json`) only when absent,
  plus `plugins.txt` listing default Git-hosted Antigravity plugins cloned into
  `GEMINI_HOME/config/plugins/` only when absent.
- `codex-home/` contains portable files installed into `CODEX_HOME` and shared
  global instructions linked to both `CODEX_HOME/AGENTS.md` and
  `GEMINI_HOME/AGENTS.md`.
- The installer renders `config.toml` and `antigravity-cli/settings.json` with
  machine-specific exact trust entries only when absent, while linking the other
  managed files.
- `.agents/skills/` contains reusable workflows linked into `AGENTS_HOME/skills`
  and `GEMINI_HOME/config/skills`.
- `scripts/install.sh` and `scripts/install.ps1` perform user-scoped
  installation.
- `codex-plugins.txt` records plugin selectors installed only through the
  explicit plugin option.
- `scripts/validate.sh`, `scripts/validate.ps1`, and installer integration
  tests provide local and CI evidence.
- `AGENTS.md`, this specification, `ROADMAP.md`, and `TASKS.md` define how the
  repository is maintained.

## Security and privacy

- Never track authentication files, session history, caches, logs, or runtime
  databases.
- Do not require administrator privileges for normal installation.
- Keep destructive actions narrowly scoped and require explicit authorization.
- Give GitHub Actions the minimum permissions required by each job.
- Pin third-party actions and let Dependabot keep those pins current.

## Compatibility

- The shell installer targets Bash on Linux and macOS.
- The PowerShell installer targets supported Windows PowerShell environments
  capable of creating symbolic links.
- Optional tools may add validation but must not make ordinary installation
  depend on unrelated developer tooling.

## Non-goals

- Mirroring the complete Codex home directory.
- Managing credentials, plugin caches or authentication, sessions, or caches.
- Installing Codex plugins without an explicit opt-in.
- Replacing project-specific `AGENTS.md` or requirements.
- Installing Codex, Claude Code, third-party review CLIs, or local model
  servers.
- Adding security scanners that do not support the repository's languages.

## Acceptance criteria

- `./scripts/validate.sh` (Linux/macOS) and `./scripts/validate.ps1` (Windows)
  pass from a clean checkout.
- Linux and macOS installer integration tests verify dry-run safety, backup
  preservation, byte-for-byte existing config preservation, correct links, generated
  GitHub trust entries, and idempotence in isolated temporary directories.
- Windows CI verifies the full repository validation and PowerShell installer
  behavior via `./scripts/validate.ps1 -RequireSymlinks`.
- Installer tests verify plugin opt-in and dry-run behavior without contacting
  a live marketplace.
- Every skill has valid front matter and the documented skill inventory matches
  the actual directories.
- The pull-request readiness workflow uses a clean local review loop
  (`coderabbit` CLI first when installed, falling back to `agy` CLI /
  independent review subagent or `codex` CLI, or an independent PR review with
  explicit disclosure when no supported local review CLI is available) and
  supports end-to-end local-to-hosted review loops without blocking on external
  CodeRabbit rate limits, exhausted quota, or caps unless a repository gate
  enforces it.
- Pull requests run validation and dependency review on the latest commit.
- Workflow documentation covers planning, implementation, review, manual
  testing, and merge gates.

## Unresolved questions

- Whether future installers should offer optional user-wide Claude Code
  instructions in addition to the repository-local `CLAUDE.md` routing.
