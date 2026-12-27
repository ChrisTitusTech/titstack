# titstack

<img width="400" height="400" alt="titstack logo" src="https://github.com/user-attachments/assets/238cb52f-00e0-423b-8f9d-4563e24bb9d8" align="center" />

Portable **Antigravity** and **Codex** configuration, command rules, profiles, and reusable agent skills for Linux, macOS, and Windows.

## Quick start (full install)

**Prerequisites:** Git (plus `curl` or `wget` on Linux/macOS to bootstrap Antigravity if missing) and, if configuring Codex, an installed **Codex** CLI/desktop app. When installing Antigravity, the installer automatically detects and installs the **Antigravity CLI (`agy`)** and **Antigravity Desktop App** if they are not already present. On Windows, enable Developer Mode (or use an administrator PowerShell) so symbolic links can be created.

**Review defaults first:** On a fresh install, titstack initializes opinionated allow-all defaults:

- **Antigravity:** [antigravity-home/settings.json](antigravity-home/settings.json) sets CLI (`agy`) defaults: `Gemini 4 Neon (Medium)`, `agentMode: "accept-edits"`, `toolPermission: "always-proceed"`, `allowNonWorkspaceAccess: true`, `enableTerminalSandbox: false`, wildcard allow rules with destructive-command deny guards, and trusts Git repositories under `~/github`. [antigravity-home/config.json](antigravity-home/config.json) sets Antigravity App to the **Turbo** preset (`AGENT_PERMISSION_PRESET_TURBO`) with the same `globalPermissionGrants` allow/deny rules (Desktop App model selection is chosen in the app UI rather than `antigravity-cli/settings.json`). [antigravity-home/plugins.txt](antigravity-home/plugins.txt) lists default Git-hosted Antigravity plugins (starting with `usage-monitor`) cloned into `~/.gemini/config/plugins/` when absent. On Linux, `install.sh` adds `--remote-debugging-port=0` to user Antigravity `.desktop` launchers so `usage-monitor` attaches on first launch. On Linux and macOS, `install.sh` installs `node` via Homebrew when missing (or warns if `node` is not on `PATH` for `agy` CLI); on Windows, `install.ps1` warns if `node` is not on `PATH`.
- **Codex:** [codex-home/config.toml](codex-home/config.toml) sets `gpt-6-astra`, `approval_policy = "never"`, `sandbox_mode = "danger-full-access"`, and trusts Git repositories under `~/github`.
- **Shared global instructions:** [codex-home/AGENTS.md](codex-home/AGENTS.md).

Adjust defaults before installing if you prefer prompts or sandboxing.

Clone to a permanent directory (the installer symlinks back to this checkout):

```bash
git clone https://github.com/ChrisTitusTech/titstack.git
cd titstack
```

Preview, then install (installs both Antigravity and Codex by default; add `--antigravity` / `-Antigravity` or `--codex` / `-Codex` to install only one):

**Linux / macOS:**

```bash
./scripts/install.sh --dry-run
./scripts/install.sh                 # Antigravity + Codex + skills
./scripts/install.sh --antigravity   # Antigravity + skills only
./scripts/install.sh --codex         # Codex + skills only
```

**Windows (PowerShell):**

```powershell
.\scripts\install.ps1 -DryRun
.\scripts\install.ps1                # Antigravity + Codex + skills
.\scripts\install.ps1 -Antigravity   # Antigravity + skills only
.\scripts\install.ps1 -Codex         # Codex + skills only
```

Restart Antigravity and/or Codex after installation.

### What the installer does

| Target | Behavior |
| --- | --- |
| Antigravity CLI (`agy`) & Desktop App | Detected automatically during Antigravity installs; installed from official `antigravity.google` releases if missing |
| `~/.gemini/AGENTS.md` | Symlinked to [codex-home/AGENTS.md](codex-home/AGENTS.md) |
| `~/.gemini/config/skills/<skill>` | Symlinked to `.agents/skills/<skill>` (Antigravity App, CLI, and IDE) |
| `~/.gemini/config/plugins/<plugin>` | Cloned from [antigravity-home/plugins.txt](antigravity-home/plugins.txt) (e.g. `usage-monitor`) **only if absent**; existing plugin directories stay untouched |
| `~/.gemini/antigravity-cli/settings.json` | Created from [antigravity-home/settings.json](antigravity-home/settings.json) + `~/github` `trustedWorkspaces` **only if absent**; existing file stays untouched |
| `~/.gemini/config/config.json` | Created from [antigravity-home/config.json](antigravity-home/config.json) (Turbo preset + shared `globalPermissionGrants` allow/deny rules) **only if absent**; existing file stays untouched |
| `~/.codex/AGENTS.md`, `~/.codex/rules`, `~/.codex/*.config.toml` | Symlinked to `codex-home/` |
| `~/.codex/config.toml` | Created from [codex-home/config.toml](codex-home/config.toml) + `~/github` repo trust **only if absent**; existing file stays untouched |
| `~/.agents/skills/<skill>` | Symlinked to `.agents/skills/<skill>` (cross-tool global skills) |
| Replaced targets | Moved to `~/.gemini/backups/` or `~/.codex/backups/` |
| Credentials, sessions, history, caches | Untouched |

- Override target roots with `GEMINI_HOME`, `CODEX_HOME`, and `AGENTS_HOME` (never point any of them at this checkout).
- Install optional Codex plugins from [codex-plugins.txt](codex-plugins.txt) with `--plugins` (Linux/macOS) or `-Plugins` (Windows).
- Test the Antigravity CLI defaults for one session without writing to disk:

  ```bash
  agy --settings antigravity-home/settings.json
  ```

## Use individual skills only

If you only want specific skills without installing configs or rules, copy or symlink any directory from `.agents/skills/` into:

- **All repositories (cross-tool: Antigravity App/CLI & Codex):** `~/.agents/skills/<skill>`
- **All repositories (Antigravity IDE, App & CLI):** `~/.gemini/config/skills/<skill>`
- **One repository (project-local):** `<repo>/.agents/skills/<skill>`

Example (Linux/macOS):

```bash
mkdir -p ~/.agents/skills
cp -r .agents/skills/pr-readiness ~/.agents/skills/
```

Example (Windows PowerShell):

```powershell
New-Item -ItemType Directory -Force "$HOME\.agents\skills" | Out-Null
Copy-Item -Recurse .agents\skills\pr-readiness "$HOME\.agents\skills\"
```

Restart your agent (or run `/skills reload` in `agy`) to load the skill.

## Using skills

Start Antigravity (`agy` or desktop app) or Codex (`codex`). Skills activate automatically when your prompt matches their description, or explicitly by name:

- **Antigravity:** `/<skill-name>` (e.g. `/pr-readiness validate this branch before opening a PR`)
- **Codex:** `$<skill-name>` (e.g. `$pr-readiness validate this branch before opening a PR`)

### Included skills

| Skill | Purpose |
| --- | --- |
| [`ai-project-manager`](.agents/skills/ai-project-manager/SKILL.md) | Create and maintain `AGENTS.md`, `SPEC.md`, `ROADMAP.md`, `TASKS.md`, phased plans, and checkpoints |
| [`pr-readiness`](.agents/skills/pr-readiness/SKILL.md) | Run local validation, local-to-hosted review loops, CI checks, and merge-readiness gates |
| [`dwm-titus`](.agents/skills/dwm-titus/SKILL.md) | Customize the dwm-titus X11 desktop (keybindings, themes, rules, panel, picom, lock, LightDM) |
| [`dwm-titus-debug`](.agents/skills/dwm-titus-debug/SKILL.md) | Read-only diagnosis of broken apps or dwm-titus desktop components (not host services) |
| [`mdbook`](.agents/skills/mdbook/SKILL.md) | Create, edit, validate, and publish mdBook projects or mdBook-based KDP manuscripts |
| [`photocraft`](.agents/skills/photocraft/SKILL.md) | Create, inspect, edit, composite, and export images via the `photocraft-cli mcp` server |
| [`quickshell`](.agents/skills/quickshell/SKILL.md) | Build, lint, and troubleshoot Quickshell QML configs or source builds |
| [`youtube-thumbnail`](.agents/skills/youtube-thumbnail/SKILL.md) | Create, edit, or review 16:9 YouTube thumbnails |

## Optional Codex profiles

Launch Codex with `--profile <name>` to layer an optional profile over `config.toml`:

| Command | Use case |
| --- | --- |
| `codex --profile ollama` | Local Ollama model (default `qwen3-coder`; override with `--model`) |
| `codex --profile llamacpp` | Local `llama-server` Responses endpoint at `http://127.0.0.1:8080/v1` |
| `codex --profile muse-spark` | Meta Model API (requires `MODEL_API_KEY`) |
| `codex --profile photocraft` | Require `photocraft-cli mcp` on startup (run from your artwork directory) |

## Update

Pull changes in your checkout, rerun the installer to link any new skills or profiles, and restart your agent:

```bash
git pull --ff-only
./scripts/install.sh   # or .\scripts\install.ps1 on Windows
```

Existing `settings.json`, `config.json`, and `config.toml` files are preserved; compare against [antigravity-home/settings.json](antigravity-home/settings.json), [antigravity-home/config.json](antigravity-home/config.json), or [codex-home/config.toml](codex-home/config.toml) to adopt new defaults manually. See [docs/SETUP.md](docs/SETUP.md) for uninstall/recovery steps.

## Documentation

- [Setup, customization, and recovery](docs/SETUP.md)
- [Skill authoring and inventory](docs/SKILLS.md)
- [Planning and pull-request workflow](docs/WORKFLOW.md)
- [PhotoCraft MCP setup](docs/PHOTOCRAFT.md)
- [Codex configuration layout](docs/CODEX_LAYOUT.md)
- [Model defaults and rationale](docs/ASTRA.md)

## Validate and contribute

Read [AGENTS.md](AGENTS.md) before contributing. Never commit credentials or machine-local runtime state. Run the repository checks before opening a PR:

```bash
./scripts/validate.sh   # Linux / macOS
```

```powershell
.\scripts\validate.ps1  # Windows PowerShell
```

Full local validation uses Python 3.11+ (or `tomli`), ShellCheck, and the Codex CLI; unavailable optional tools are skipped locally and checked in CI.

## License

Original repository content is under the [MIT License](LICENSE). Third-party reference material retains its upstream license and attribution.
