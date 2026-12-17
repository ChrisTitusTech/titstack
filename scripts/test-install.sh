#!/usr/bin/env bash
set -euo pipefail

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

printf 'installer integration test passed\n'
