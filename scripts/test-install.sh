#!/usr/bin/env bash
set -euo pipefail
unset HOMEBREW_CASK_OPTS CUSTOM_TEST_APPIMAGE_DIR XDG_DATA_HOME

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
task_test_root="$(mktemp -d "${TMPDIR:-/tmp}/titstack-install-test.XXXXXX")"
test_codex_home="$task_test_root/codex home"
test_gemini_home="$task_test_root/gemini home"
test_agents_home="$task_test_root/agents home"
test_user_home="$task_test_root/user home"
test_github_repo="$test_user_home/github/nested/project"
python_cmd=""
python_seen=0

for candidate in python3 python; do
  if ! command -v "$candidate" >/dev/null 2>&1; then
    continue
  fi
  python_seen=1
  if "$candidate" -c 'import sys; __import__("tomllib" if sys.version_info >= (3, 11) else "tomli")' >/dev/null 2>&1; then
    python_cmd="$candidate"
    break
  fi
done

cleanup() {
  if [[ -d "$task_test_root" && "$(basename "$task_test_root")" == titstack-install-test.* ]]; then
    rm -rf -- "$task_test_root"
  fi
}
trap cleanup EXIT

fail() {
  printf 'error: %s\n' "$1" >&2
  exit 1
}

if [[ -z "$python_cmd" && $python_seen -eq 1 ]]; then
  fail "Python requires tomllib or the tomli compatibility package"
fi

assert_link() {
  local target="$1"
  local source="$2"

  [[ -L "$target" ]] || fail "expected symbolic link: $target"
  [[ "$(readlink "$target")" == "$source" ]] ||
    fail "unexpected link target: $target"
}

fake_bin="$task_test_root/fake bin"
mkdir -p "$fake_bin"
cat >"$fake_bin/git" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
if [[ -n "${AGY_GIT_TEST_LOG:-}" ]]; then
  printf '%s\n' "$*" >>"$AGY_GIT_TEST_LOG"
fi
if [[ "${1:-}" == "clone" ]]; then
  target="${!#}"
  mkdir -p "$target"
  printf '{"name":"%s"}\n' "$(basename "$target")" >"$target/plugin.json"
fi
EOF
chmod +x "$fake_bin/git"
cat >"$fake_bin/agy" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
chmod +x "$fake_bin/agy"
cat >"$fake_bin/antigravity" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
chmod +x "$fake_bin/antigravity"
cat >"$fake_bin/node" <<'EOF'
#!/usr/bin/env bash
if [[ "${1:-}" == "-v" || "${1:-}" == "--version" ]]; then
  printf 'v22.5.0\n'
fi
exit 0
EOF
chmod +x "$fake_bin/node"
mkdir -p "$test_user_home/Applications/Antigravity.app/Contents/MacOS"
printf '#!/usr/bin/env bash\nexit 0\n' >"$test_user_home/Applications/Antigravity.app/Contents/MacOS/Antigravity"
chmod +x "$test_user_home/Applications/Antigravity.app/Contents/MacOS/Antigravity"
base_path="$PATH"
export PATH="$fake_bin:$PATH"

mkdir -p "$test_codex_home" "$test_gemini_home/antigravity-cli" "$test_gemini_home/config/plugins/usage-monitor"
mkdir -p "$test_github_repo/.git"
printf 'existing plugin marker\n' >"$test_gemini_home/config/plugins/usage-monitor/marker.txt"
printf 'original global instructions\n' >"$test_codex_home/AGENTS.md"
printf 'original gemini instructions\n' >"$test_gemini_home/AGENTS.md"
cat >"$test_gemini_home/antigravity-cli/settings.json" <<'EOF'
{
  "model": "Gemini 4 Hydrogen (Low)",
  "toolPermission": "request-review"
}
EOF
cat >"$test_gemini_home/config/config.json" <<'EOF'
{
  "plugins": {
    "personal": {
      "enabled": true
    }
  },
  "userSettings": {
    "permissionPreset": "AGENT_PERMISSION_PRESET_AUTO"
  }
}
EOF
cp "$test_gemini_home/antigravity-cli/settings.json" "$task_test_root/original-agy-settings.json"
cp "$test_gemini_home/config/config.json" "$task_test_root/original-agy-config.json"
cat >"$test_codex_home/config.toml" <<'EOF'
# Personal settings and formatting must survive upgrades.
model = "personal-model"
model_reasoning_effort = "low"
approval_policy = "on-request"
sandbox_mode = "workspace-write"

notify = [
  "example-notifier",
  "turn-ended",
]

[plugins."example@personal"]
enabled = true

[marketplaces.personal]
source = "example"

[hooks.state]

[hooks.state."example"]
trusted_hash = "sha256:example"

[notice]
hide_example = true

[mcp_servers.node_repl]
command = "node"

[shell_environment_policy.set]
EXAMPLE_RUNTIME_PATH = "example"

[mcp_servers.photocraft]
command = "my-photocraft-wrapper"
args = ["mcp"]

[mcp_servers.custom]
command = "custom-server"

[projects."/personal/project"]
trust_level = "untrusted"

[features]
fast_mode = true
EOF
cp "$test_codex_home/config.toml" "$task_test_root/original-config.toml"

existing_git_log="$task_test_root/existing-git-calls.log"
AGY_GIT_TEST_LOG="$existing_git_log" HOME="$test_user_home" CODEX_HOME="$test_codex_home" GEMINI_HOME="$test_gemini_home" AGENTS_HOME="$test_agents_home" \
  "$repo_root/scripts/install.sh" >/dev/null
[[ ! -e "$existing_git_log" ]] ||
  fail "installation cloned over an existing Antigravity plugin"
[[ "$(cat "$test_gemini_home/config/plugins/usage-monitor/marker.txt")" == "existing plugin marker" ]] ||
  fail "installation changed existing Antigravity plugin content"

assert_link "$test_codex_home/AGENTS.md" "$repo_root/codex-home/AGENTS.md"
assert_link "$test_gemini_home/AGENTS.md" "$repo_root/codex-home/AGENTS.md"
[[ -f "$test_codex_home/config.toml" && ! -L "$test_codex_home/config.toml" ]] ||
  fail "expected generated config file: $test_codex_home/config.toml"
cmp "$task_test_root/original-config.toml" "$test_codex_home/config.toml" ||
  fail "installation changed existing config"
cmp "$task_test_root/original-agy-settings.json" "$test_gemini_home/antigravity-cli/settings.json" ||
  fail "installation changed existing Antigravity settings.json"
cmp "$task_test_root/original-agy-config.json" "$test_gemini_home/config/config.json" ||
  fail "installation changed existing Antigravity config.json"
assert_link "$test_codex_home/rules" "$repo_root/codex-home/rules"
assert_link "$test_codex_home/ollama.config.toml" "$repo_root/codex-home/ollama.config.toml"
assert_link "$test_codex_home/llamacpp.config.toml" "$repo_root/codex-home/llamacpp.config.toml"
assert_link "$test_codex_home/photocraft.config.toml" "$repo_root/codex-home/photocraft.config.toml"

for skill_dir in "$repo_root"/.agents/skills/*; do
  [[ -d "$skill_dir" ]] || continue
  assert_link "$test_agents_home/skills/$(basename "$skill_dir")" "$skill_dir"
  assert_link "$test_gemini_home/config/skills/$(basename "$skill_dir")" "$skill_dir"
done

shopt -s nullglob
gemini_instruction_backups=("$test_gemini_home"/backups/titstack-*/AGENTS.md)
shopt -u nullglob
[[ ${#gemini_instruction_backups[@]} -eq 1 ]] ||
  fail "expected one Gemini AGENTS.md backup, found ${#gemini_instruction_backups[@]}"
[[ "$(sed -n '1p' "${gemini_instruction_backups[0]}")" == "original gemini instructions" ]] ||
  fail "Gemini AGENTS.md backup content changed"

shopt -s nullglob
instruction_backups=("$test_codex_home"/backups/titstack-*/AGENTS.md)
shopt -u nullglob
[[ ${#instruction_backups[@]} -eq 1 ]] ||
  fail "expected one AGENTS.md backup, found ${#instruction_backups[@]}"
[[ "$(sed -n '1p' "${instruction_backups[0]}")" == "original global instructions" ]] ||
  fail "AGENTS.md backup content changed"
shopt -s nullglob
config_backups=("$test_codex_home"/backups/titstack-*/config.toml)
shopt -u nullglob
[[ ${#config_backups[@]} -eq 0 ]] ||
  fail "expected no config.toml backups, found ${#config_backups[@]}"

link_fixture_dir="$task_test_root/link fixtures"
mkdir -p "$link_fixture_dir"
ln -s "$repo_root/codex-home/AGENTS.md" "$link_fixture_dir/managed instructions"
rm -- "$test_codex_home/AGENTS.md"
ln -s "../link fixtures/managed instructions" "$test_codex_home/AGENTS.md"
raw_instruction_target="$(readlink "$test_codex_home/AGENTS.md")"

HOME="$test_user_home" CODEX_HOME="$test_codex_home" GEMINI_HOME="$test_gemini_home" AGENTS_HOME="$test_agents_home" \
  "$repo_root/scripts/install.sh" >/dev/null
[[ "$(readlink "$test_codex_home/AGENTS.md")" == "$raw_instruction_target" ]] ||
  fail "idempotent install replaced an equivalent relative link"

shopt -s nullglob
instruction_backups=("$test_codex_home"/backups/titstack-*/AGENTS.md)
shopt -u nullglob
[[ ${#instruction_backups[@]} -eq 1 ]] ||
  fail "idempotent install created another AGENTS.md backup"
shopt -s nullglob
gemini_instruction_backups=("$test_gemini_home"/backups/titstack-*/AGENTS.md)
shopt -u nullglob
[[ ${#gemini_instruction_backups[@]} -eq 1 ]] ||
  fail "idempotent install created another Gemini AGENTS.md backup"
shopt -s nullglob
config_backups=("$test_codex_home"/backups/titstack-*/config.toml)
shopt -u nullglob
[[ ${#config_backups[@]} -eq 0 ]] ||
  fail "idempotent install created another config.toml backup"
cmp "$task_test_root/original-config.toml" "$test_codex_home/config.toml" ||
  fail "repeat installation changed existing config"
cmp "$task_test_root/original-agy-settings.json" "$test_gemini_home/antigravity-cli/settings.json" ||
  fail "repeat installation changed existing Antigravity settings.json"
cmp "$task_test_root/original-agy-config.json" "$test_gemini_home/config/config.json" ||
  fail "repeat installation changed existing Antigravity config.json"

# Existing configs survive dry runs and symbolic links are not replaced.
HOME="$test_user_home" CODEX_HOME="$test_codex_home" GEMINI_HOME="$test_gemini_home" AGENTS_HOME="$test_agents_home" \
  "$repo_root/scripts/install.sh" --dry-run >/dev/null
cmp "$task_test_root/original-config.toml" "$test_codex_home/config.toml" ||
  fail "dry-run changed existing config"
rm -- "$test_codex_home/config.toml"
ln -s "$task_test_root/original-config.toml" "$test_codex_home/config.toml"
rm -- "$test_gemini_home/antigravity-cli/settings.json"
ln -s "$task_test_root/original-agy-settings.json" "$test_gemini_home/antigravity-cli/settings.json"
HOME="$test_user_home" CODEX_HOME="$test_codex_home" GEMINI_HOME="$test_gemini_home" AGENTS_HOME="$test_agents_home" \
  "$repo_root/scripts/install.sh" >/dev/null
assert_link "$test_codex_home/config.toml" "$task_test_root/original-config.toml"
assert_link "$test_gemini_home/antigravity-cli/settings.json" "$task_test_root/original-agy-settings.json"

rm -- "$test_codex_home/rules"
ln -s "$repo_root/codex-home/rules/." "$test_codex_home/rules"
raw_rules_target="$(readlink "$test_codex_home/rules")"
HOME="$test_user_home" CODEX_HOME="$test_codex_home" GEMINI_HOME="$test_gemini_home" AGENTS_HOME="$test_agents_home" \
  "$repo_root/scripts/install.sh" >/dev/null
[[ "$(readlink "$test_codex_home/rules")" == "$raw_rules_target" ]] ||
  fail "idempotent install replaced an equivalent normalized link"

cycle_fixture_dir="$task_test_root/cycle fixtures"
mkdir -p "$cycle_fixture_dir"
ln -s "cycle-b" "$cycle_fixture_dir/cycle-a"
ln -s "cycle-a" "$cycle_fixture_dir/cycle-b"
rm -- "$test_codex_home/ollama.config.toml"
ln -s "../cycle fixtures/cycle-a" "$test_codex_home/ollama.config.toml"
cycle_error_log="$task_test_root/cycle-error.log"

HOME="$test_user_home" CODEX_HOME="$test_codex_home" GEMINI_HOME="$test_gemini_home" AGENTS_HOME="$test_agents_home" \
  "$repo_root/scripts/install.sh" >/dev/null 2>"$cycle_error_log"
grep -q '^error: too many symbolic-link hops:' "$cycle_error_log" ||
  fail "cyclic link did not report a bounded-resolution error"
assert_link "$test_codex_home/ollama.config.toml" "$repo_root/codex-home/ollama.config.toml"

plugin_log="$task_test_root/plugin-calls.log"
cat >"$fake_bin/codex" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$CODEX_PLUGIN_TEST_LOG"
EOF
chmod +x "$fake_bin/codex"

plugin_codex_home="$task_test_root/plugin codex"
plugin_gemini_home="$task_test_root/plugin gemini"
plugin_agents_home="$task_test_root/plugin agents"
fresh_git_log="$task_test_root/fresh-git-calls.log"
HOME="$test_user_home" CODEX_PLUGIN_TEST_LOG="$plugin_log" AGY_GIT_TEST_LOG="$fresh_git_log" \
  CODEX_HOME="$plugin_codex_home" GEMINI_HOME="$plugin_gemini_home" AGENTS_HOME="$plugin_agents_home" \
  "$repo_root/scripts/install.sh" --plugins >/dev/null

[[ -f "$plugin_gemini_home/config/plugins/usage-monitor/plugin.json" ]] ||
  fail "fresh Antigravity install did not clone usage-monitor plugin"
expected_git_prefix="clone --filter=blob:none --single-branch https://github.com/yuhuan-dev/antigravity-usage-monitor.git $plugin_gemini_home/config/plugins/.titstack-plugin-stage."
actual_git_call="$(cat "$fresh_git_log")"
[[ "$actual_git_call" == "$expected_git_prefix"*/usage-monitor ]] ||
  fail "installer did not clone usage-monitor with expected staged git arguments"
shopt -s nullglob
leftover_stages=("$plugin_gemini_home"/config/plugins/.titstack-plugin-stage.*)
shopt -u nullglob
[[ ${#leftover_stages[@]} -eq 0 ]] ||
  fail "installer left behind plugin staging directory"

# A new installation still receives valid defaults and discovered trust entries.
grep -Fqx "[projects.\"$test_user_home/github\"]" "$plugin_codex_home/config.toml" ||
  fail "fresh config does not trust the user GitHub root"
grep -Fqx "[projects.\"$test_github_repo\"]" "$plugin_codex_home/config.toml" ||
  fail "fresh config does not trust a nested repository"
if [[ -n "$python_cmd" ]]; then
  "$python_cmd" -c 'import pathlib, sys; tomllib = __import__("tomllib" if sys.version_info >= (3, 11) else "tomli"); config = tomllib.loads(pathlib.Path(sys.argv[1]).read_text()); assert config["features"]["fast_mode"] is False' \
    "$plugin_codex_home/config.toml"
  "$python_cmd" - "$plugin_gemini_home/antigravity-cli/settings.json" "$plugin_gemini_home/config/config.json" "$test_user_home/github" "$test_github_repo" <<'PY'
import json
import pathlib
import sys

settings = json.loads(pathlib.Path(sys.argv[1]).read_text(encoding="utf-8"))
app_config = json.loads(pathlib.Path(sys.argv[2]).read_text(encoding="utf-8"))
github_root, nested_repo = sys.argv[3], sys.argv[4]

assert settings["model"] == "Gemini 4 Neon (Medium)"
assert settings["toolPermission"] == "always-proceed"
assert settings["allowNonWorkspaceAccess"] is True
assert settings["enableTerminalSandbox"] is False
assert github_root in settings["trustedWorkspaces"]
assert nested_repo in settings["trustedWorkspaces"]
assert app_config["userSettings"]["permissionPreset"] == "AGENT_PERMISSION_PRESET_TURBO"
assert app_config["userSettings"]["nonWorkspaceFileAccessPolicy"] == "AGENT_SETTING_POLICY_ALLOW"
assert app_config["userSettings"]["enableTerminalSandbox"] is False
assert app_config["userSettings"]["globalPermissionGrants"]["allow"] == settings["permissions"]["allow"]
assert app_config["userSettings"]["globalPermissionGrants"]["deny"] == settings["permissions"]["deny"]
PY
fi
cp "$plugin_codex_home/config.toml" "$task_test_root/fresh-config.toml"
cp "$plugin_gemini_home/antigravity-cli/settings.json" "$task_test_root/fresh-agy-settings.json"
cp "$plugin_gemini_home/config/config.json" "$task_test_root/fresh-agy-config.json"
repeat_git_log="$task_test_root/repeat-git-calls.log"
HOME="$test_user_home" AGY_GIT_TEST_LOG="$repeat_git_log" CODEX_HOME="$plugin_codex_home" GEMINI_HOME="$plugin_gemini_home" AGENTS_HOME="$plugin_agents_home" \
  "$repo_root/scripts/install.sh" >/dev/null
[[ ! -e "$repeat_git_log" ]] ||
  fail "repeat installation re-cloned existing Antigravity plugin"
cmp "$task_test_root/fresh-config.toml" "$plugin_codex_home/config.toml" ||
  fail "repeat installation changed initialized config"
cmp "$task_test_root/fresh-agy-settings.json" "$plugin_gemini_home/antigravity-cli/settings.json" ||
  fail "repeat installation changed initialized Antigravity settings.json"
cmp "$task_test_root/fresh-agy-config.json" "$plugin_gemini_home/config/config.json" ||
  fail "repeat installation changed initialized Antigravity config.json"

expected_plugin_calls="$(sed 's/^/plugin add /' "$repo_root/codex-plugins.txt")"
actual_plugin_calls="$(sed -n '1,$p' "$plugin_log")"
[[ "$actual_plugin_calls" == "$expected_plugin_calls" ]] ||
  fail "installer did not install the expected Codex plugins"

# Single-target installs only touch the requested tool plus shared skills.
agy_only_codex="$task_test_root/agy only codex"
agy_only_gemini="$task_test_root/agy only gemini"
agy_only_agents="$task_test_root/agy only agents"
HOME="$test_user_home" CODEX_HOME="$agy_only_codex" GEMINI_HOME="$agy_only_gemini" AGENTS_HOME="$agy_only_agents" \
  "$repo_root/scripts/install.sh" --antigravity >/dev/null
[[ ! -e "$agy_only_codex" && ! -L "$agy_only_codex" ]] ||
  fail "--antigravity created CODEX_HOME"
assert_link "$agy_only_gemini/AGENTS.md" "$repo_root/codex-home/AGENTS.md"
[[ -f "$agy_only_gemini/antigravity-cli/settings.json" ]] ||
  fail "--antigravity did not create settings.json"
[[ -f "$agy_only_gemini/config/config.json" ]] ||
  fail "--antigravity did not create config.json"
assert_link "$agy_only_agents/skills/pr-readiness" "$repo_root/.agents/skills/pr-readiness"
assert_link "$agy_only_gemini/config/skills/pr-readiness" "$repo_root/.agents/skills/pr-readiness"
[[ -f "$agy_only_gemini/config/plugins/usage-monitor/plugin.json" ]] ||
  fail "--antigravity did not clone usage-monitor plugin"

if HOME="$test_user_home" CODEX_HOME="$agy_only_codex" GEMINI_HOME="$agy_only_gemini" AGENTS_HOME="$agy_only_agents" \
  "$repo_root/scripts/install.sh" --antigravity --plugins >/dev/null 2>&1; then
  fail "--antigravity --plugins should fail"
fi

codex_only_codex="$task_test_root/codex only codex"
codex_only_gemini="$task_test_root/codex only gemini"
codex_only_agents="$task_test_root/codex only agents"
HOME="$test_user_home" CODEX_HOME="$codex_only_codex" GEMINI_HOME="$codex_only_gemini" AGENTS_HOME="$codex_only_agents" \
  "$repo_root/scripts/install.sh" --codex >/dev/null
[[ ! -e "$codex_only_gemini" && ! -L "$codex_only_gemini" ]] ||
  fail "--codex created GEMINI_HOME"
assert_link "$codex_only_codex/AGENTS.md" "$repo_root/codex-home/AGENTS.md"
assert_link "$codex_only_agents/skills/pr-readiness" "$repo_root/.agents/skills/pr-readiness"

dry_run_codex_home="$task_test_root/dry run codex"
dry_run_gemini_home="$task_test_root/dry run gemini"
dry_run_agents_home="$task_test_root/dry run agents"
dry_run_plugin_log="$task_test_root/dry-run-plugin-calls.log"
dry_run_git_log="$task_test_root/dry-run-git-calls.log"
HOME="$test_user_home" CODEX_PLUGIN_TEST_LOG="$dry_run_plugin_log" AGY_GIT_TEST_LOG="$dry_run_git_log" \
  CODEX_HOME="$dry_run_codex_home" GEMINI_HOME="$dry_run_gemini_home" AGENTS_HOME="$dry_run_agents_home" \
  "$repo_root/scripts/install.sh" --dry-run --plugins >/dev/null
[[ ! -e "$dry_run_codex_home" && ! -L "$dry_run_codex_home" ]] ||
  fail "dry-run created CODEX_HOME"
[[ ! -e "$dry_run_gemini_home" && ! -L "$dry_run_gemini_home" ]] ||
  fail "dry-run created GEMINI_HOME"
[[ ! -e "$dry_run_agents_home" && ! -L "$dry_run_agents_home" ]] ||
  fail "dry-run created AGENTS_HOME"
[[ ! -e "$dry_run_plugin_log" ]] || fail "dry-run invoked Codex plugin installation"
[[ ! -e "$dry_run_git_log" ]] || fail "dry-run invoked git for Antigravity plugin installation"

control_user_home="$task_test_root/control user home"
control_repo="$control_user_home/github/bad"$'\n'"project"
control_codex_home="$task_test_root/control codex"
control_gemini_home="$task_test_root/control gemini"
control_agents_home="$task_test_root/control agents"
control_error_log="$task_test_root/control-error.log"
mkdir -p "$control_repo/.git"

if HOME="$control_user_home" CODEX_HOME="$control_codex_home" GEMINI_HOME="$control_gemini_home" AGENTS_HOME="$control_agents_home" \
  "$repo_root/scripts/install.sh" --dry-run >/dev/null 2>"$control_error_log"; then
  fail "installer accepted a project path containing a control character"
fi
grep -q '^error: project path contains unsupported control characters:' "$control_error_log" ||
  fail "installer did not report the invalid project path"
[[ ! -e "$control_codex_home" && ! -L "$control_codex_home" ]] ||
  fail "invalid project path changed CODEX_HOME"
[[ ! -e "$control_gemini_home" && ! -L "$control_gemini_home" ]] ||
  fail "invalid project path changed GEMINI_HOME"

# Invalid config targets must fail before changing global instructions.
for kind in directory dangling; do
  invalid_home="$task_test_root/invalid $kind"
  mkdir -p "$invalid_home"
  printf 'keep instructions\n' >"$invalid_home/AGENTS.md"
  if [[ "$kind" == directory ]]; then
    mkdir "$invalid_home/config.toml"
  else
    ln -s "$invalid_home/missing.toml" "$invalid_home/config.toml"
  fi
  if HOME="$test_user_home" CODEX_HOME="$invalid_home" GEMINI_HOME="$test_gemini_home" AGENTS_HOME="$test_agents_home" \
    "$repo_root/scripts/install.sh" --codex >"$task_test_root/invalid.log" 2>&1; then
    fail "installer accepted $kind config target"
  fi
  grep -q 'config.toml must be a regular file or a link to one' "$task_test_root/invalid.log" ||
    fail "invalid config target did not produce expected diagnostic"
  [[ ! -L "$invalid_home/AGENTS.md" && "$(cat "$invalid_home/AGENTS.md")" == 'keep instructions' ]] ||
    fail "invalid config target changed instructions"

  invalid_gemini="$task_test_root/invalid gemini $kind"
  mkdir -p "$invalid_gemini/antigravity-cli"
  printf 'keep gemini instructions\n' >"$invalid_gemini/AGENTS.md"
  if [[ "$kind" == directory ]]; then
    mkdir "$invalid_gemini/antigravity-cli/settings.json"
  else
    ln -s "$invalid_gemini/missing.json" "$invalid_gemini/antigravity-cli/settings.json"
  fi
  if HOME="$test_user_home" CODEX_HOME="$test_codex_home" GEMINI_HOME="$invalid_gemini" AGENTS_HOME="$test_agents_home" \
    "$repo_root/scripts/install.sh" --antigravity >"$task_test_root/invalid-gemini.log" 2>&1; then
    fail "installer accepted $kind Antigravity settings target"
  fi
  grep -q 'settings.json must be a regular file or a link to one' "$task_test_root/invalid-gemini.log" ||
    fail "invalid Antigravity settings target did not produce expected diagnostic"
  [[ ! -L "$invalid_gemini/AGENTS.md" && "$(cat "$invalid_gemini/AGENTS.md")" == 'keep gemini instructions' ]] ||
    fail "invalid Antigravity settings target changed instructions"
done

# Invalid Antigravity plugin targets must fail before changing global instructions.
for plugin_kind in file dangling; do
  invalid_plugin_gemini="$task_test_root/invalid plugin $plugin_kind"
  mkdir -p "$invalid_plugin_gemini/config/plugins"
  printf 'keep gemini instructions\n' >"$invalid_plugin_gemini/AGENTS.md"
  if [[ "$plugin_kind" == file ]]; then
    printf 'not a directory\n' >"$invalid_plugin_gemini/config/plugins/usage-monitor"
  else
    ln -s "$invalid_plugin_gemini/missing-plugin" "$invalid_plugin_gemini/config/plugins/usage-monitor"
  fi
  if HOME="$test_user_home" CODEX_HOME="$test_codex_home" GEMINI_HOME="$invalid_plugin_gemini" AGENTS_HOME="$test_agents_home" \
    "$repo_root/scripts/install.sh" --antigravity >"$task_test_root/invalid-plugin.log" 2>&1; then
    fail "installer accepted $plugin_kind Antigravity plugin target"
  fi
  grep -q 'Antigravity plugin target must be a directory or a link to one' "$task_test_root/invalid-plugin.log" ||
    fail "invalid Antigravity plugin target did not produce expected diagnostic"
  [[ ! -L "$invalid_plugin_gemini/AGENTS.md" && "$(cat "$invalid_plugin_gemini/AGENTS.md")" == 'keep gemini instructions' ]] ||
    fail "invalid Antigravity plugin target changed instructions"
done

# Invalid Antigravity plugins root must fail before changing global instructions.
invalid_plugins_root_gemini="$task_test_root/invalid plugins root"
mkdir -p "$invalid_plugins_root_gemini/config"
printf 'keep gemini instructions\n' >"$invalid_plugins_root_gemini/AGENTS.md"
printf 'not a directory\n' >"$invalid_plugins_root_gemini/config/plugins"
if HOME="$test_user_home" CODEX_HOME="$test_codex_home" GEMINI_HOME="$invalid_plugins_root_gemini" AGENTS_HOME="$test_agents_home" \
  "$repo_root/scripts/install.sh" --antigravity >"$task_test_root/invalid-plugins-root.log" 2>&1; then
  fail "installer accepted file Antigravity plugins root"
fi
grep -q 'Antigravity plugins directory must be a directory or a link to one' "$task_test_root/invalid-plugins-root.log" ||
  fail "invalid Antigravity plugins root did not produce expected diagnostic"
[[ ! -L "$invalid_plugins_root_gemini/AGENTS.md" && "$(cat "$invalid_plugins_root_gemini/AGENTS.md")" == 'keep gemini instructions' ]] ||
  fail "invalid Antigravity plugins root changed instructions"

# Verify Antigravity CLI and Desktop App detection and automatic installation.
clean_path=""
IFS=':' read -r -a path_entries <<<"$base_path"
for path_entry in "${path_entries[@]}"; do
  [[ -n "$path_entry" ]] || continue
  if [[ -x "$path_entry/agy" || -x "$path_entry/antigravity" || -x "$path_entry/antigravity-app" || -x "$path_entry/brew" || -x "$path_entry/node" ]]; then
    if [[ ! -x "$path_entry/bash" && ! -x "$path_entry/sh" ]]; then
      continue
    fi
  fi
  if [[ -z "$clean_path" ]]; then
    clean_path="$path_entry"
  else
    clean_path="$clean_path:$path_entry"
  fi
done

host_os="$(uname -s)"
host_arch="$(uname -m)"
can_test_missing_cli=true
can_test_missing_app=true
if PATH="$clean_path" command -v agy >/dev/null 2>&1; then
  can_test_missing_cli=false
fi
if [[ "$host_os" == "Darwin" ]]; then
  if [[ -d "/Applications/Antigravity.app" ]]; then
    can_test_missing_app=false
  fi
else
  if PATH="$clean_path" command -v antigravity >/dev/null 2>&1 ||
    PATH="$clean_path" command -v antigravity-app >/dev/null 2>&1 ||
    [[ -x "/opt/antigravity/antigravity-app" || -x "/opt/antigravity/antigravity" || -x "/opt/Antigravity/antigravity-app" || -x "/opt/Antigravity/antigravity" || -x "/opt/Antigravity/Antigravity" ]]; then
    can_test_missing_app=false
  fi
fi

if "$can_test_missing_cli" && "$can_test_missing_app"; then
  bootstrap_bin="$task_test_root/bootstrap bin"
  mkdir -p "$bootstrap_bin"
  cp "$fake_bin/git" "$bootstrap_bin/git"
  cp "$fake_bin/node" "$bootstrap_bin/node"

  case "$host_os:$host_arch" in
    Linux:x86_64 | Linux:amd64)
      test_platform_dir="linux-x64"
      test_asset_name="Antigravity.tar.gz"
      ;;
    Linux:arm64 | Linux:aarch64)
      test_platform_dir="linux-arm"
      test_asset_name="Antigravity.tar.gz"
      ;;
    Darwin:arm64 | Darwin:aarch64)
      test_platform_dir="darwin-arm"
      test_asset_name="Antigravity.dmg"
      ;;
    Darwin:x86_64 | Darwin:amd64)
      test_platform_dir="darwin-x64"
      test_asset_name="Antigravity.dmg"
      ;;
    *)
      test_platform_dir=""
      test_asset_name=""
      ;;
  esac

  if [[ -n "$test_platform_dir" ]]; then
    test_archive_fixture=""
    if [[ "$host_os" == "Linux" ]]; then
      archive_src="$task_test_root/fake-app-src/Antigravity-x64"
      mkdir -p "$archive_src/resources/app.asar.unpacked"
      cat >"$archive_src/antigravity-app" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
      chmod +x "$archive_src/antigravity-app"
      if [[ -n "$python_cmd" ]]; then
        "$python_cmd" - "$archive_src/resources/app.asar.unpacked/icon.ico" <<'PY'
import pathlib
import struct
import sys

png = b"\x89PNG\r\n\x1a\n" + b"\x00" * 16
header = struct.pack("<HHH", 0, 1, 1)
entry = struct.pack("<BBBBHHII", 0, 0, 0, 0, 1, 32, len(png), 22)
pathlib.Path(sys.argv[1]).write_bytes(header + entry + png)
PY
      fi
      test_archive_fixture="$task_test_root/fake-Antigravity.tar.gz"
      tar -czf "$test_archive_fixture" -C "$task_test_root/fake-app-src" Antigravity-x64
    else
      test_archive_fixture="$task_test_root/fake-Antigravity.dmg"
      printf 'fake dmg\n' >"$test_archive_fixture"
      cat >"$bootstrap_bin/hdiutil" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
action="${1:-}"
if [[ "$action" == "attach" ]]; then
  mount_point=""
  while [[ $# -gt 0 ]]; do
    if [[ "$1" == "-mountpoint" ]]; then
      mount_point="${2:-}"
      shift 2
      continue
    fi
    shift
  done
  mkdir -p "$mount_point/Antigravity.app/Contents/MacOS"
  printf '#!/usr/bin/env bash\nexit 0\n' >"$mount_point/Antigravity.app/Contents/MacOS/Antigravity"
  chmod +x "$mount_point/Antigravity.app/Contents/MacOS/Antigravity"
fi
EOF
      chmod +x "$bootstrap_bin/hdiutil"
    fi

    cat >"$bootstrap_bin/curl" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
out_file=""
url=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    -o)
      out_file="${2:-}"
      shift 2
      ;;
    -*)
      shift
      ;;
    *)
      url="$1"
      shift
      ;;
  esac
done
if [[ -n "${AGY_CURL_TEST_LOG:-}" ]]; then
  printf '%s\n' "$url" >>"$AGY_CURL_TEST_LOG"
fi
case "$url" in
  https://antigravity.google/cli/install.sh)
    cat >"$out_file" <<'CLI_EOF'
#!/usr/bin/env bash
set -euo pipefail
mkdir -p "$HOME/.local/bin"
printf '#!/usr/bin/env bash\nexit 0\n' >"$HOME/.local/bin/agy"
chmod +x "$HOME/.local/bin/agy"
CLI_EOF
    ;;
  https://antigravity.google/docs/getting-started.md)
    printf '[Download](https://storage.googleapis.com/antigravity-public/antigravity-hub/2.99.0-12345/%s/%s)\n' \
      "$AGY_TEST_PLATFORM_DIR" "$AGY_TEST_ASSET_NAME" >"$out_file"
    ;;
  https://storage.googleapis.com/antigravity-public/antigravity-hub/*)
    cp "$AGY_TEST_ARCHIVE_FIXTURE" "$out_file"
    ;;
  *)
    printf 'unexpected curl url: %s\n' "$url" >&2
    exit 1
    ;;
esac
EOF
    chmod +x "$bootstrap_bin/curl"

    missing_home="$task_test_root/missing home"
    missing_codex="$task_test_root/missing codex"
    missing_gemini="$task_test_root/missing gemini"
    missing_agents="$task_test_root/missing agents"
    mkdir -p "$missing_home"
    bootstrap_path="$bootstrap_bin:$clean_path"

    # Dry-run reports missing CLI and App without downloading anything.
    if [[ "$host_os" != "Linux" ]] || ! PATH="$bootstrap_path" command -v brew >/dev/null 2>&1; then
      dry_curl_log="$task_test_root/dry-curl.log"
      dry_bootstrap_out="$(
        PATH="$bootstrap_path" HOME="$missing_home" \
          CODEX_HOME="$missing_codex" GEMINI_HOME="$missing_gemini" AGENTS_HOME="$missing_agents" \
          AGY_CURL_TEST_LOG="$dry_curl_log" AGY_TEST_PLATFORM_DIR="$test_platform_dir" \
          AGY_TEST_ASSET_NAME="$test_asset_name" AGY_TEST_ARCHIVE_FIXTURE="$test_archive_fixture" \
          "$repo_root/scripts/install.sh" --dry-run --antigravity
      )"
      grep -Fq 'would install: Antigravity CLI' <<<"$dry_bootstrap_out" ||
        fail "dry-run did not report missing Antigravity CLI"
      grep -Fq 'would install: Antigravity App' <<<"$dry_bootstrap_out" ||
        fail "dry-run did not report missing Antigravity App"
      [[ ! -e "$dry_curl_log" ]] ||
        fail "dry-run invoked curl for Antigravity installation"

      # --codex must not check or install Antigravity CLI or App.
      codex_curl_log="$task_test_root/codex-curl.log"
      PATH="$bootstrap_path" HOME="$missing_home" \
        CODEX_HOME="$missing_codex" GEMINI_HOME="$missing_gemini" AGENTS_HOME="$missing_agents" \
        AGY_CURL_TEST_LOG="$codex_curl_log" \
        "$repo_root/scripts/install.sh" --codex >/dev/null
      [[ ! -e "$codex_curl_log" ]] ||
        fail "--codex invoked curl for Antigravity installation"

      # Real --antigravity install installs both CLI and Desktop App when missing.
      install_curl_log="$task_test_root/install-curl.log"
      PATH="$bootstrap_path" HOME="$missing_home" \
        CODEX_HOME="$missing_codex" GEMINI_HOME="$missing_gemini" AGENTS_HOME="$missing_agents" \
        AGY_CURL_TEST_LOG="$install_curl_log" AGY_TEST_PLATFORM_DIR="$test_platform_dir" \
        AGY_TEST_ASSET_NAME="$test_asset_name" AGY_TEST_ARCHIVE_FIXTURE="$test_archive_fixture" \
        "$repo_root/scripts/install.sh" --antigravity >/dev/null
      [[ -x "$missing_home/.local/bin/agy" ]] ||
        fail "installer did not install missing Antigravity CLI"
      if [[ "$host_os" == "Linux" ]]; then
        [[ -x "$missing_home/.local/share/antigravity/antigravity-app" ]] ||
          fail "installer did not extract Antigravity App on Linux"
        assert_link "$missing_home/.local/bin/antigravity" "$missing_home/.local/share/antigravity/antigravity-app"
        [[ -f "$missing_home/.local/share/applications/antigravity.desktop" ]] ||
          fail "installer did not create Antigravity desktop entry on Linux"
        grep -Fqx "Exec=\"$missing_home/.local/bin/antigravity\" --remote-debugging-port=0 %U" "$missing_home/.local/share/applications/antigravity.desktop" ||
          fail "installer did not configure --remote-debugging-port=0 in Antigravity desktop entry"
        if [[ -n "$python_cmd" ]]; then
          [[ -f "$missing_home/.local/share/antigravity/antigravity.png" ]] ||
            fail "installer did not extract Antigravity desktop icon PNG on Linux"
          grep -Fqx "Icon=$missing_home/.local/share/antigravity/antigravity.png" "$missing_home/.local/share/applications/antigravity.desktop" ||
            fail "installer did not set Icon path in Antigravity desktop entry"
        fi
      else
        [[ -x "$missing_home/Applications/Antigravity.app/Contents/MacOS/Antigravity" ]] ||
          fail "installer did not install Antigravity.app into user Applications on macOS"
      fi
      grep -Fqx 'https://antigravity.google/cli/install.sh' "$install_curl_log" ||
        fail "installer did not fetch Antigravity CLI install script"
      grep -Fqx 'https://antigravity.google/docs/getting-started.md' "$install_curl_log" ||
        fail "installer did not fetch getting-started doc for Antigravity App"

      # Repeat install detects both CLI and App and skips downloads.
      repeat_curl_log="$task_test_root/repeat-curl.log"
      repeat_bootstrap_out="$(
        PATH="$bootstrap_path" HOME="$missing_home" \
          CODEX_HOME="$missing_codex" GEMINI_HOME="$missing_gemini" AGENTS_HOME="$missing_agents" \
          AGY_CURL_TEST_LOG="$repeat_curl_log" \
          "$repo_root/scripts/install.sh" --antigravity
      )"
      [[ ! -e "$repeat_curl_log" ]] ||
        fail "repeat install downloaded Antigravity again after it was installed"
      grep -Fq 'already installed: Antigravity CLI' <<<"$repeat_bootstrap_out" ||
        fail "repeat install did not report already-installed Antigravity CLI"
      grep -Fq 'already installed: Antigravity App' <<<"$repeat_bootstrap_out" ||
        fail "repeat install did not report already-installed Antigravity App"
    fi

    if [[ "$host_os" == "Linux" ]]; then
      brew_bin="$task_test_root/brew bin"
      brew_home="$task_test_root/brew home"
      brew_codex="$task_test_root/brew codex"
      brew_gemini="$task_test_root/brew gemini"
      brew_agents="$task_test_root/brew agents"
      brew_log="$task_test_root/brew-calls.log"
      brew_curl_log="$task_test_root/brew-curl.log"
      mkdir -p "$brew_bin" "$brew_home/.local/bin"
      printf '#!/usr/bin/env bash\nexit 0\n' >"$brew_home/.local/bin/agy"
      chmod +x "$brew_home/.local/bin/agy"
      cp "$fake_bin/git" "$brew_bin/git"
      cat >"$brew_bin/brew" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
if [[ -n "${AGY_BREW_TEST_LOG:-}" ]]; then
  printf '%s\n' "$*" >>"$AGY_BREW_TEST_LOG"
fi
if [[ "${1:-}" == "install" && "${2:-}" == "--cask" && "${3:-}" == "antigravity" ]]; then
  mkdir -p "$HOME/Applications" "$HOME/.local/share/applications"
  printf '#!/usr/bin/env bash\nexit 0\n' >"$HOME/Applications/Antigravity.AppImage"
  chmod +x "$HOME/Applications/Antigravity.AppImage"
  cat >"$HOME/.local/share/applications/antigravity-app.desktop" <<DESKTOP_EOF
[Desktop Entry]
Name=Antigravity App
Exec=env DESKTOPINTEGRATION=1 $HOME/Applications/Antigravity.AppImage --no-sandbox %U
Type=Application
DESKTOP_EOF
fi
EOF
      chmod +x "$brew_bin/brew"
      brew_dry_out="$(
        PATH="$brew_bin:$bootstrap_path" HOME="$brew_home" \
          CODEX_HOME="$brew_codex" GEMINI_HOME="$brew_gemini" AGENTS_HOME="$brew_agents" \
          AGY_BREW_TEST_LOG="$brew_log" AGY_CURL_TEST_LOG="$brew_curl_log" \
          "$repo_root/scripts/install.sh" --dry-run --antigravity
      )"
      grep -Fq '+ brew install --cask antigravity' <<<"$brew_dry_out" ||
        fail "dry-run did not report Homebrew cask install for Antigravity App"
      grep -Fq 'would install: Antigravity App' <<<"$brew_dry_out" ||
        fail "dry-run did not report missing Antigravity App with Homebrew"
      if [[ -e "$brew_log" ]] && grep -Eq '^install([[:space:]]|$)' "$brew_log"; then
        fail "dry-run invoked brew install"
      fi
      [[ ! -e "$brew_curl_log" ]] || fail "dry-run invoked curl with Homebrew"
      rm -f "$brew_log"

      brew_install_out="$(
        PATH="$brew_bin:$bootstrap_path" HOME="$brew_home" \
          CODEX_HOME="$brew_codex" GEMINI_HOME="$brew_gemini" AGENTS_HOME="$brew_agents" \
          AGY_BREW_TEST_LOG="$brew_log" AGY_CURL_TEST_LOG="$brew_curl_log" \
          "$repo_root/scripts/install.sh" --antigravity
      )"
      grep -Fqx 'install --cask antigravity' "$brew_log" ||
        fail "installer did not run brew install --cask antigravity"
      [[ ! -e "$brew_curl_log" ]] || fail "installer invoked curl when Homebrew was available"
      grep -Fq "installed: Antigravity App ($brew_home/Applications/Antigravity.AppImage)" <<<"$brew_install_out" ||
        fail "installer did not report Homebrew-installed Antigravity App"
      grep -Fqx "Exec=env DESKTOPINTEGRATION=1 $brew_home/Applications/Antigravity.AppImage --no-sandbox --remote-debugging-port=0 %U" \
        "$brew_home/.local/share/applications/antigravity-app.desktop" ||
        fail "installer did not add --remote-debugging-port=0 to Homebrew desktop launcher"
      cp "$brew_home/.local/share/applications/antigravity-app.desktop" "$task_test_root/brew-desktop-after.desktop"

      brew_repeat_log="$task_test_root/brew-repeat.log"
      brew_repeat_out="$(
        PATH="$brew_bin:$bootstrap_path" HOME="$brew_home" \
          CODEX_HOME="$brew_codex" GEMINI_HOME="$brew_gemini" AGENTS_HOME="$brew_agents" \
          AGY_BREW_TEST_LOG="$brew_repeat_log" AGY_CURL_TEST_LOG="$brew_curl_log" \
          "$repo_root/scripts/install.sh" --antigravity
      )"
      [[ ! -e "$brew_repeat_log" ]] || fail "repeat install invoked brew after AppImage was installed"
      grep -Fq "already installed: Antigravity App ($brew_home/Applications/Antigravity.AppImage)" <<<"$brew_repeat_out" ||
        fail "repeat install did not detect Homebrew-installed Antigravity AppImage"
      cmp "$task_test_root/brew-desktop-after.desktop" "$brew_home/.local/share/applications/antigravity-app.desktop" ||
        fail "repeat install modified already-configured Antigravity desktop launcher"

      # Existing Linux desktop launcher patching respects --dry-run, handles XDG_DATA_HOME,
      # and skips Antigravity IDE launchers (both antigravity-ide and IDE binaries named antigravity).
      cdp_home="$task_test_root/cdp home"
      cdp_xdg="$task_test_root/cdp xdg"
      cdp_ide_dir="$task_test_root/cdp ide"
      mkdir -p "$cdp_home/.local/share/applications" "$cdp_home/.local/bin" \
        "$cdp_xdg/applications" "$cdp_ide_dir/resources/app"
      printf '#!/usr/bin/env bash\nexit 0\n' >"$cdp_home/.local/bin/agy"
      chmod +x "$cdp_home/.local/bin/agy"
      printf '#!/usr/bin/env bash\nexit 0\n' >"$cdp_home/.local/bin/antigravity-app"
      chmod +x "$cdp_home/.local/bin/antigravity-app"
      printf '{}\n' >"$cdp_ide_dir/resources/app/product.json"
      printf '#!/usr/bin/env bash\nexit 0\n' >"$cdp_ide_dir/antigravity"
      chmod +x "$cdp_ide_dir/antigravity"
      cat >"$cdp_home/.local/share/applications/antigravity-app.desktop" <<'EOF'
[Desktop Entry]
Name=Antigravity App
Exec=env DESKTOPINTEGRATION=1 /opt/Antigravity.AppImage --no-sandbox %U
Type=Application
EOF
      cat >"$cdp_home/.local/share/applications/antigravity.desktop" <<EOF
[Desktop Entry]
Name=Antigravity IDE
Exec="$cdp_ide_dir/antigravity" %U
Type=Application
EOF
      cat >"$cdp_xdg/applications/antigravity-app.desktop" <<'EOF'
[Desktop Entry]
Name=Antigravity App XDG
Exec=/opt/Antigravity.AppImage -- %U
Type=Application
EOF
      chmod 444 "$cdp_xdg/applications/antigravity-app.desktop"
      cp "$cdp_home/.local/share/applications/antigravity-app.desktop" "$task_test_root/cdp-before.desktop"
      cp "$cdp_home/.local/share/applications/antigravity.desktop" "$task_test_root/cdp-ide-before.desktop"
      cdp_dry_out="$(
        PATH="$bootstrap_path" HOME="$cdp_home" XDG_DATA_HOME="$cdp_xdg/" \
          CODEX_HOME="$task_test_root/cdp codex" GEMINI_HOME="$task_test_root/cdp gemini" AGENTS_HOME="$task_test_root/cdp agents" \
          "$repo_root/scripts/install.sh" --dry-run --antigravity
      )"
      grep -Fq "would configure: Antigravity desktop launcher ($cdp_home/.local/share/applications/antigravity-app.desktop)" <<<"$cdp_dry_out" ||
        fail "dry-run did not report desktop launcher CDP configuration"
      grep -Fq "would configure: Antigravity desktop launcher ($cdp_xdg/applications/antigravity-app.desktop)" <<<"$cdp_dry_out" ||
        fail "dry-run did not report XDG_DATA_HOME desktop launcher CDP configuration"
      cmp "$task_test_root/cdp-before.desktop" "$cdp_home/.local/share/applications/antigravity-app.desktop" ||
        fail "dry-run modified Antigravity desktop launcher"

      PATH="$bootstrap_path" HOME="$cdp_home" XDG_DATA_HOME="$cdp_xdg/" \
        CODEX_HOME="$task_test_root/cdp codex" GEMINI_HOME="$task_test_root/cdp gemini" AGENTS_HOME="$task_test_root/cdp agents" \
        "$repo_root/scripts/install.sh" --antigravity >/dev/null
      cmp "$task_test_root/cdp-ide-before.desktop" "$cdp_home/.local/share/applications/antigravity.desktop" ||
        fail "installer modified Antigravity IDE desktop launcher"
      grep -Fqx 'Exec=/opt/Antigravity.AppImage --remote-debugging-port=0 -- %U' \
        "$cdp_xdg/applications/antigravity-app.desktop" ||
        fail "installer did not patch read-only XDG_DATA_HOME desktop launcher before --"
      cdp_xdg_mode="$(stat -c '%a' -- "$cdp_xdg/applications/antigravity-app.desktop")"
      [[ "$cdp_xdg_mode" == "444" ]] ||
        fail "installer changed mode of read-only XDG_DATA_HOME desktop launcher (expected 444, got $cdp_xdg_mode)"
      chmod u+w -- "$cdp_xdg/applications/antigravity-app.desktop"

      # Bare executable names resolve via PATH for IDE detection, and quoted " -- " is never split.
      cat >"$cdp_home/.local/share/applications/antigravity.desktop" <<'EOF'
[Desktop Entry]
Name=Antigravity IDE Bare
Exec=antigravity %U
Type=Application
EOF
      cp "$cdp_home/.local/share/applications/antigravity.desktop" "$task_test_root/cdp-ide-bare-before.desktop"
      cat >"$cdp_xdg/applications/antigravity-app.desktop" <<'EOF'
[Desktop Entry]
Name=Antigravity App Quoted Dash
Exec="/home/user -- apps/.local/bin/antigravity" %U
Type=Application
EOF
      PATH="$cdp_ide_dir:$bootstrap_path" HOME="$cdp_home" XDG_DATA_HOME="$cdp_xdg" \
        CODEX_HOME="$task_test_root/cdp codex" GEMINI_HOME="$task_test_root/cdp gemini" AGENTS_HOME="$task_test_root/cdp agents" \
        "$repo_root/scripts/install.sh" --antigravity >/dev/null
      cmp "$task_test_root/cdp-ide-bare-before.desktop" "$cdp_home/.local/share/applications/antigravity.desktop" ||
        fail "installer modified bare-name Antigravity IDE desktop launcher resolved from PATH"
      grep -Fqx 'Exec="/home/user -- apps/.local/bin/antigravity" --remote-debugging-port=0 %U' \
        "$cdp_xdg/applications/antigravity-app.desktop" ||
        fail "installer corrupted quoted executable path containing --"

      # Flags after unquoted -- do not suppress CDP injection before --.
      cat >"$cdp_xdg/applications/antigravity-app.desktop" <<'EOF'
[Desktop Entry]
Name=Antigravity App Post-Separator Flag
Exec=/opt/Antigravity.AppImage -- --remote-debugging-port=9222
Type=Application
EOF
      PATH="$cdp_ide_dir:$bootstrap_path" HOME="$cdp_home" XDG_DATA_HOME="$cdp_xdg" \
        CODEX_HOME="$task_test_root/cdp codex" GEMINI_HOME="$task_test_root/cdp gemini" AGENTS_HOME="$task_test_root/cdp agents" \
        "$repo_root/scripts/install.sh" --antigravity >/dev/null
      grep -Fqx 'Exec=/opt/Antigravity.AppImage --remote-debugging-port=0 -- --remote-debugging-port=9222' \
        "$cdp_xdg/applications/antigravity-app.desktop" ||
        fail "installer skipped CDP injection because of --remote-debugging-port after unquoted --"

      # Quoted "--" separator is still decoded and honored as an argument separator.
      cat >"$cdp_xdg/applications/antigravity-app.desktop" <<'EOF'
[Desktop Entry]
Name=Antigravity App Quoted Separator
Exec=/opt/Antigravity.AppImage "--" %U
Type=Application
EOF
      PATH="$cdp_ide_dir:$bootstrap_path" HOME="$cdp_home" XDG_DATA_HOME="$cdp_xdg" \
        CODEX_HOME="$task_test_root/cdp codex" GEMINI_HOME="$task_test_root/cdp gemini" AGENTS_HOME="$task_test_root/cdp agents" \
        "$repo_root/scripts/install.sh" --antigravity >/dev/null
      grep -Fqx 'Exec=/opt/Antigravity.AppImage --remote-debugging-port=0 "--" %U' \
        "$cdp_xdg/applications/antigravity-app.desktop" ||
        fail "installer did not insert --remote-debugging-port=0 before quoted \"--\" separator"

      # Custom HOMEBREW_CASK_OPTS --appimagedir (including spaces when quoted) works without Python
      # and is detected on rerun even when HOMEBREW_CASK_OPTS is unset via brew cask metadata.
      custom_appimage_dir="$task_test_root/custom apps"
      custom_brew_home="$task_test_root/custom brew home"
      custom_brew_codex="$task_test_root/custom brew codex"
      custom_brew_gemini="$task_test_root/custom brew gemini"
      custom_brew_agents="$task_test_root/custom brew agents"
      no_python_bin="$task_test_root/no python bin"
      mkdir -p "$custom_brew_home/.local/bin" "$no_python_bin"
      for req_cmd in bash sh env dirname basename uname date mkdir cp ln chmod rm mktemp cat readlink find sort grep mv tr sed; do
        if req_cmd_path="$(PATH="$bootstrap_path" command -v "$req_cmd" 2>/dev/null)"; then
          ln -s "$req_cmd_path" "$no_python_bin/$req_cmd"
        fi
      done
      cp "$fake_bin/git" "$no_python_bin/git"
      cp "$fake_bin/node" "$no_python_bin/node"
      if PATH="$brew_bin:$no_python_bin" command -v python3 >/dev/null 2>&1 ||
        PATH="$brew_bin:$no_python_bin" command -v python >/dev/null 2>&1; then
        fail "no-python test PATH unexpectedly contained Python"
      fi
      printf '#!/usr/bin/env bash\nexit 0\n' >"$custom_brew_home/.local/bin/agy"
      chmod +x "$custom_brew_home/.local/bin/agy"
      cat >"$brew_bin/brew" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
if [[ -n "${AGY_BREW_TEST_LOG:-}" ]]; then
  printf '%s\n' "$*" >>"$AGY_BREW_TEST_LOG"
fi
if [[ "${1:-}" == "install" && "${2:-}" == "--cask" && "${3:-}" == "antigravity" ]]; then
  mkdir -p "$CUSTOM_TEST_APPIMAGE_DIR"
  printf '#!/usr/bin/env bash\nexit 0\n' >"$CUSTOM_TEST_APPIMAGE_DIR/Antigravity.AppImage"
  chmod +x "$CUSTOM_TEST_APPIMAGE_DIR/Antigravity.AppImage"
elif [[ "${1:-}" == "info" && "${2:-}" == "--cask" && "${3:-}" == "--json=v2" && "${4:-}" == "antigravity" ]]; then
  if [[ -n "${CUSTOM_TEST_APPIMAGE_DIR:-}" && -x "$CUSTOM_TEST_APPIMAGE_DIR/Antigravity.AppImage" ]]; then
    printf '{"casks":[{"token":"antigravity","installed":"2.99.0","artifacts":[{"app_image":["Antigravity.AppImage"],"target":"%s/Antigravity.AppImage"}]}]}\n' \
      "$CUSTOM_TEST_APPIMAGE_DIR"
  else
    printf '{"casks":[{"token":"antigravity","installed":null,"artifacts":[]}]}\n'
  fi
fi
EOF
      chmod +x "$brew_bin/brew"
      custom_brew_out="$(
        PATH="$brew_bin:$no_python_bin" HOME="$custom_brew_home" \
          HOMEBREW_CASK_OPTS="--appimagedir='$custom_appimage_dir'" \
          CUSTOM_TEST_APPIMAGE_DIR="$custom_appimage_dir" \
          CODEX_HOME="$custom_brew_codex" GEMINI_HOME="$custom_brew_gemini" AGENTS_HOME="$custom_brew_agents" \
          "$repo_root/scripts/install.sh" --antigravity
      )"
      grep -Fq "installed: Antigravity App ($custom_appimage_dir/Antigravity.AppImage)" <<<"$custom_brew_out" ||
        fail "installer did not detect Homebrew AppImage in custom --appimagedir without Python"

      if [[ -n "$python_cmd" ]] || PATH="$bootstrap_path" command -v jq >/dev/null 2>&1; then
        custom_rerun_log="$task_test_root/custom-brew-rerun.log"
        custom_rerun_out="$(
          PATH="$brew_bin:$bootstrap_path" HOME="$custom_brew_home" \
            CUSTOM_TEST_APPIMAGE_DIR="$custom_appimage_dir" \
            AGY_BREW_TEST_LOG="$custom_rerun_log" \
            CODEX_HOME="$custom_brew_codex" GEMINI_HOME="$custom_brew_gemini" AGENTS_HOME="$custom_brew_agents" \
            "$repo_root/scripts/install.sh" --antigravity
        )"
        if [[ -e "$custom_rerun_log" ]] && grep -Eq '^install([[:space:]]|$)' "$custom_rerun_log"; then
          fail "rerun without HOMEBREW_CASK_OPTS invoked brew install despite installed custom AppImage"
        fi
        grep -Fq "already installed: Antigravity App ($custom_appimage_dir/Antigravity.AppImage)" <<<"$custom_rerun_out" ||
          fail "rerun without HOMEBREW_CASK_OPTS did not detect Homebrew AppImage from cask metadata"
      fi

      # Non-executable existing AppImage fails preflight before mutating GEMINI_HOME.
      conflict_brew_home="$task_test_root/conflict brew home"
      conflict_brew_gemini="$task_test_root/conflict brew gemini"
      mkdir -p "$conflict_brew_home/.local/bin" "$conflict_brew_home/Applications"
      printf '#!/usr/bin/env bash\nexit 0\n' >"$conflict_brew_home/.local/bin/agy"
      chmod +x "$conflict_brew_home/.local/bin/agy"
      printf 'not executable\n' >"$conflict_brew_home/Applications/Antigravity.AppImage"
      if PATH="$brew_bin:$bootstrap_path" HOME="$conflict_brew_home" \
        CODEX_HOME="$task_test_root/conflict brew codex" GEMINI_HOME="$conflict_brew_gemini" AGENTS_HOME="$task_test_root/conflict brew agents" \
        "$repo_root/scripts/install.sh" --antigravity >"$task_test_root/brew-conflict.log" 2>&1; then
        fail "installer accepted non-executable AppImage target"
      fi
      grep -q 'Antigravity AppImage already exists without being executable:' "$task_test_root/brew-conflict.log" ||
        fail "AppImage conflict did not report expected preflight error"
      [[ ! -e "$conflict_brew_gemini" && ! -L "$conflict_brew_gemini" ]] ||
        fail "AppImage preflight failure mutated GEMINI_HOME"

      # Brew success without producing a detectable AppImage reports an error.
      noop_brew_home="$task_test_root/noop brew home"
      mkdir -p "$noop_brew_home/.local/bin"
      printf '#!/usr/bin/env bash\nexit 0\n' >"$noop_brew_home/.local/bin/agy"
      chmod +x "$noop_brew_home/.local/bin/agy"
      printf '#!/usr/bin/env bash\nexit 0\n' >"$brew_bin/brew"
      chmod +x "$brew_bin/brew"
      if PATH="$brew_bin:$bootstrap_path" HOME="$noop_brew_home" \
        CODEX_HOME="$task_test_root/noop brew codex" GEMINI_HOME="$task_test_root/noop brew gemini" AGENTS_HOME="$task_test_root/noop brew agents" \
        "$repo_root/scripts/install.sh" --antigravity >"$task_test_root/brew-noop.log" 2>&1; then
        fail "installer succeeded when brew did not produce a detectable AppImage"
      fi
      grep -q 'Homebrew installed Antigravity cask, but the app was not detected' "$task_test_root/brew-noop.log" ||
        fail "missing brew AppImage did not report expected error"

      # antigravity-app is detected alongside an Antigravity IDE binary named antigravity.
      ide_coexist_bin="$task_test_root/ide coexist bin"
      ide_coexist_home="$task_test_root/ide coexist home"
      mkdir -p "$ide_coexist_bin/resources/app" "$ide_coexist_home/.local/bin"
      printf '{}\n' >"$ide_coexist_bin/resources/app/product.json"
      printf '#!/usr/bin/env bash\nexit 0\n' >"$ide_coexist_bin/antigravity"
      chmod +x "$ide_coexist_bin/antigravity"
      printf '#!/usr/bin/env bash\nexit 0\n' >"$ide_coexist_home/.local/bin/antigravity-app"
      chmod +x "$ide_coexist_home/.local/bin/antigravity-app"
      printf '#!/usr/bin/env bash\nexit 0\n' >"$ide_coexist_home/.local/bin/agy"
      chmod +x "$ide_coexist_home/.local/bin/agy"
      ide_coexist_out="$(
        PATH="$ide_coexist_bin:$bootstrap_path" HOME="$ide_coexist_home" \
          CODEX_HOME="$task_test_root/ide coexist codex" GEMINI_HOME="$task_test_root/ide coexist gemini" AGENTS_HOME="$task_test_root/ide coexist agents" \
          "$repo_root/scripts/install.sh" --dry-run --antigravity
      )"
      grep -Fq "already installed: Antigravity App ($ide_coexist_home/.local/bin/antigravity-app)" <<<"$ide_coexist_out" ||
        fail "installer did not detect antigravity-app alongside Antigravity IDE"
    fi
  fi
fi

# Verify Node.js runtime handling for usage-monitor on both Linux and macOS (with and without brew).
node_test_bin="$task_test_root/node test bin"
mkdir -p "$node_test_bin"
for req_cmd in bash sh env dirname basename uname date mkdir cp ln chmod rm mktemp cat readlink find sort grep mv tr sed; do
  if req_cmd_path="$(PATH="$clean_path" command -v "$req_cmd" 2>/dev/null)"; then
    ln -s "$req_cmd_path" "$node_test_bin/$req_cmd"
  fi
done
cp "$fake_bin/git" "$node_test_bin/git"
cp "$fake_bin/agy" "$node_test_bin/agy"
cp "$fake_bin/antigravity" "$node_test_bin/antigravity"

if ! PATH="$node_test_bin" command -v node >/dev/null 2>&1; then
  node_warn_err="$task_test_root/node-warn.err"
  PATH="$node_test_bin" HOME="$test_user_home" \
    CODEX_HOME="$task_test_root/node warn codex" GEMINI_HOME="$task_test_root/node warn gemini" AGENTS_HOME="$task_test_root/node warn agents" \
    "$repo_root/scripts/install.sh" --antigravity >/dev/null 2>"$node_warn_err"
  grep -Fq 'Node.js (22.5+) was not found on PATH; usage-monitor in Antigravity CLI requires node on PATH' "$node_warn_err" ||
    fail "missing node without brew did not print expected usage-monitor warning"

  node_brew_bin="$task_test_root/node brew bin"
  mkdir -p "$node_brew_bin"
  node_brew_log="$task_test_root/node-brew.log"
  cat >"$node_brew_bin/brew" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
if [[ -n "${AGY_NODE_BREW_LOG:-}" ]]; then
  printf '%s\n' "$*" >>"$AGY_NODE_BREW_LOG"
fi
if [[ "${1:-}" == "install" && "${2:-}" == "node" ]]; then
  cat >"$(dirname "$0")/node" <<'NODE_EOF'
#!/usr/bin/env bash
if [[ "${1:-}" == "-v" || "${1:-}" == "--version" ]]; then
  printf 'v22.5.0\n'
fi
exit 0
NODE_EOF
  chmod +x "$(dirname "$0")/node"
elif [[ "${1:-}" == "--prefix" && -n "${AGY_NODE_BREW_PREFIX:-}" ]]; then
  printf '%s\n' "$AGY_NODE_BREW_PREFIX"
fi
EOF
  chmod +x "$node_brew_bin/brew"

  # Outdated Node.js (< 22.5) on PATH and under brew --prefix/bin warns instead of reporting installed.
  old_node_bin="$task_test_root/old node bin"
  old_node_err="$task_test_root/old-node.err"
  mkdir -p "$old_node_bin"
  cat >"$old_node_bin/node" <<'EOF'
#!/usr/bin/env bash
if [[ "${1:-}" == "-v" || "${1:-}" == "--version" ]]; then
  printf 'v20.18.0\n'
fi
exit 0
EOF
  chmod +x "$old_node_bin/node"
  old_node_out="$(
    PATH="$old_node_bin:$node_test_bin" HOME="$test_user_home" \
      CODEX_HOME="$task_test_root/old node codex" GEMINI_HOME="$task_test_root/old node gemini" AGENTS_HOME="$task_test_root/old node agents" \
      "$repo_root/scripts/install.sh" --antigravity 2>"$old_node_err"
  )"
  ! grep -Fq 'already installed: Node.js' <<<"$old_node_out" ||
    fail "outdated Node.js on PATH was reported as already installed"
  grep -Fq 'Node.js 22.5+ is recommended for usage-monitor; found v20.18.0' "$old_node_err" ||
    fail "outdated Node.js on PATH did not emit version warning"

  old_brew_prefix="$task_test_root/old brew prefix"
  old_brew_err="$task_test_root/old-brew-node.err"
  mkdir -p "$old_brew_prefix/bin"
  cp "$old_node_bin/node" "$old_brew_prefix/bin/node"
  old_brew_out="$(
    PATH="$node_brew_bin:$node_test_bin" HOME="$test_user_home" \
      AGY_NODE_BREW_PREFIX="$old_brew_prefix" \
      CODEX_HOME="$task_test_root/old brew codex" GEMINI_HOME="$task_test_root/old brew gemini" AGENTS_HOME="$task_test_root/old brew agents" \
      "$repo_root/scripts/install.sh" --antigravity 2>"$old_brew_err"
  )"
  ! grep -Fq 'already installed: Node.js' <<<"$old_brew_out" ||
    fail "outdated Homebrew Node.js was reported as already installed"
  grep -Fq 'Node.js 22.5+ is recommended for usage-monitor; found v20.18.0' "$old_brew_err" ||
    fail "outdated Homebrew Node.js did not emit version warning"
  grep -Fq "add $old_brew_prefix/bin to PATH" "$old_brew_err" ||
    fail "outdated Homebrew Node.js did not emit PATH warning"

  node_dry_out="$(
    PATH="$node_brew_bin:$node_test_bin" HOME="$test_user_home" \
      AGY_NODE_BREW_LOG="$node_brew_log" \
      CODEX_HOME="$task_test_root/node brew codex" GEMINI_HOME="$task_test_root/node brew gemini" AGENTS_HOME="$task_test_root/node brew agents" \
      "$repo_root/scripts/install.sh" --dry-run --antigravity
  )"
  grep -Fq '+ brew install node' <<<"$node_dry_out" ||
    fail "dry-run did not report brew install node when node is missing"
  grep -Fq 'would install: Node.js (for usage-monitor)' <<<"$node_dry_out" ||
    fail "dry-run did not report missing Node.js for usage-monitor"
  if [[ -e "$node_brew_log" ]] && grep -Eq '^install([[:space:]]|$)' "$node_brew_log"; then
    fail "dry-run invoked brew install node"
  fi
  rm -f "$node_brew_log"

  node_install_out="$(
    PATH="$node_brew_bin:$node_test_bin" HOME="$test_user_home" \
      AGY_NODE_BREW_LOG="$node_brew_log" \
      CODEX_HOME="$task_test_root/node brew codex" GEMINI_HOME="$task_test_root/node brew gemini" AGENTS_HOME="$task_test_root/node brew agents" \
      "$repo_root/scripts/install.sh" --antigravity
  )"
  grep -Fqx 'install node' "$node_brew_log" ||
    fail "installer did not run brew install node when node is missing"
  grep -Fq "installed: Node.js ($node_brew_bin/node)" <<<"$node_install_out" ||
    fail "installer did not report Homebrew-installed Node.js"

  rm -f "$node_brew_log"
  node_repeat_out="$(
    PATH="$node_brew_bin:$node_test_bin" HOME="$test_user_home" \
      AGY_NODE_BREW_LOG="$node_brew_log" \
      CODEX_HOME="$task_test_root/node brew codex" GEMINI_HOME="$task_test_root/node brew gemini" AGENTS_HOME="$task_test_root/node brew agents" \
      "$repo_root/scripts/install.sh" --antigravity
  )"
  [[ ! -e "$node_brew_log" ]] || fail "repeat install invoked brew after node was installed"
  grep -Fq "already installed: Node.js ($node_brew_bin/node)" <<<"$node_repeat_out" ||
    fail "repeat install did not detect installed Node.js"
fi

printf 'installer integration test passed\n'
