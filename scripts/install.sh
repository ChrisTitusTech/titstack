#!/usr/bin/env bash
set -euo pipefail

dry_run=false
install_plugins=false
select_antigravity=false
select_codex=false

while [[ $# -gt 0 ]]; do
  case "$1" in
    --dry-run)
      dry_run=true
      ;;
    --plugins)
      install_plugins=true
      ;;
    --antigravity)
      select_antigravity=true
      ;;
    --codex)
      select_codex=true
      ;;
    *)
      printf 'usage: %s [--dry-run] [--plugins] [--antigravity] [--codex]\n' "$0" >&2
      exit 2
      ;;
  esac
  shift
done

if ! "$select_antigravity" && ! "$select_codex"; then
  install_antigravity=true
  install_codex=true
else
  install_antigravity="$select_antigravity"
  install_codex="$select_codex"
fi

if "$install_plugins" && ! "$install_codex"; then
  printf 'error: --plugins applies to Codex installs only\n' >&2
  exit 2
fi

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
codex_home="${CODEX_HOME:-$HOME/.codex}"
gemini_home="${GEMINI_HOME:-$HOME/.gemini}"
agents_home="${AGENTS_HOME:-$HOME/.agents}"
timestamp="$(date +%Y%m%d-%H%M%S)"
codex_backup_root="$codex_home/backups/titstack-$timestamp-$$"
gemini_backup_root="$gemini_home/backups/titstack-$timestamp-$$"
plugin_manifest="$repo_root/codex-plugins.txt"
agy_plugins_manifest="$repo_root/antigravity-home/plugins.txt"
codex_config_source="$repo_root/codex-home/config.toml"
agy_settings_source="$repo_root/antigravity-home/settings.json"
agy_config_source="$repo_root/antigravity-home/config.json"
github_root="$HOME/github"
rendered_codex_config=""
rendered_agy_settings=""
agy_plugin_staging_dir=""
agy_plugin_lock_path=""

if "$install_plugins"; then
  if [[ ! -f "$plugin_manifest" ]]; then
    printf 'error: plugin manifest does not exist: %s\n' "$plugin_manifest" >&2
    exit 1
  fi
  if ! "$dry_run" && ! command -v codex >/dev/null 2>&1; then
    printf 'error: codex is required when using --plugins\n' >&2
    exit 1
  fi
fi

run() {
  if "$dry_run"; then
    printf '+'
    printf ' %q' "$@"
    printf '\n'
  else
    "$@"
  fi
}

release_plugin_lock() {
  local lock_path="$agy_plugin_lock_path"

  [[ -n "$lock_path" ]] || return 0
  if [[ -L "$lock_path" && "$(readlink "$lock_path" 2>/dev/null || true)" == "pid-$$" ]]; then
    rm -f -- "$lock_path" 2>/dev/null || true
  fi
  agy_plugin_lock_path=""
}

cleanup() {
  if [[ -n "$rendered_codex_config" && -f "$rendered_codex_config" ]]; then
    rm -f -- "$rendered_codex_config"
  fi
  if [[ -n "$rendered_agy_settings" && -f "$rendered_agy_settings" ]]; then
    rm -f -- "$rendered_agy_settings"
  fi
  if [[ -n "$agy_plugin_staging_dir" && -d "$agy_plugin_staging_dir" ]]; then
    rm -rf -- "$agy_plugin_staging_dir"
  fi
  release_plugin_lock
}
trap cleanup EXIT

ensure_parent() {
  run mkdir -p "$(dirname "$1")"
}

resolve_path() {
  local path="$1"
  local directory
  local hops=0
  local link_target

  while [[ -L "$path" ]]; do
    hops=$((hops + 1))
    if ((hops > 64)); then
      printf 'error: too many symbolic-link hops: %s\n' "$1" >&2
      return 2
    fi

    if ! directory="$(cd -P "$(dirname "$path")" && pwd)"; then
      return 1
    fi
    if ! link_target="$(readlink "$path")"; then
      return 1
    fi
    if [[ "$link_target" == /* ]]; then
      path="$link_target"
    else
      path="$directory/$link_target"
    fi
  done

  if [[ -d "$path" ]]; then
    if ! directory="$(cd -P "$path" && pwd)"; then
      return 1
    fi
    printf '%s\n' "$directory"
    return
  fi

  if ! directory="$(cd -P "$(dirname "$path")" && pwd)"; then
    return 1
  fi
  printf '%s/%s\n' "$directory" "$(basename "$path")"
}

backup_path_for() {
  local target="$1"
  local relative

  if [[ "$target" == "$codex_home/"* ]]; then
    relative="${target#"$codex_home"/}"
    printf '%s/%s\n' "$codex_backup_root" "$relative"
    return
  fi

  if [[ "$target" == "$gemini_home/"* ]]; then
    relative="${target#"$gemini_home"/}"
    printf '%s/%s\n' "$gemini_backup_root" "$relative"
    return
  fi

  if [[ "$target" == "$agents_home/"* ]]; then
    relative="${target#"$agents_home"/}"
    if "$install_codex"; then
      printf '%s/agents/%s\n' "$codex_backup_root" "$relative"
    else
      printf '%s/agents/%s\n' "$gemini_backup_root" "$relative"
    fi
    return
  fi

  printf 'error: managed target is outside CODEX_HOME, GEMINI_HOME, and AGENTS_HOME: %s\n' "$target" >&2
  exit 1
}

link_managed_path() {
  local source="$1"
  local target="$2"

  if [[ ! -e "$source" ]]; then
    printf 'error: managed source does not exist: %s\n' "$source" >&2
    exit 1
  fi

  ensure_parent "$target"

  if [[ -L "$target" ]]; then
    local resolved_source
    local resolved_target=""
    local resolve_status=0

    if ! resolved_source="$(resolve_path "$source")"; then
      return 1
    fi

    if resolved_target="$(resolve_path "$target")"; then
      resolve_status=0
    else
      resolve_status=$?
    fi

    if ((resolve_status != 0 && resolve_status != 2)); then
      return "$resolve_status"
    fi

    if ((resolve_status == 0)) && [[ "$resolved_target" == "$resolved_source" ]]; then
      printf 'already linked: %s\n' "$target"
      return
    fi
  fi

  if [[ -e "$target" || -L "$target" ]]; then
    local backup
    backup="$(backup_path_for "$target")"
    ensure_parent "$backup"
    run mv "$target" "$backup"
    printf 'backed up: %s -> %s\n' "$target" "$backup"
  fi

  run ln -s "$source" "$target"
  printf 'linked: %s -> %s\n' "$target" "$source"
}

validate_project_path() {
  local project_path="$1"

  if [[ "$project_path" =~ [[:cntrl:]] ]]; then
    printf 'error: project path contains unsupported control characters: %q\n' \
      "$project_path" >&2
    exit 1
  fi
}

escape_quoted_string() {
  local value="$1"
  value="${value//\\/\\\\}"
  value="${value//\"/\\\"}"
  printf '%s' "$value"
}

collect_trusted_projects() {
  local git_marker
  local project_path
  local existing
  local seen

  trusted_projects=()
  validate_project_path "$github_root"
  trusted_projects+=("$github_root")

  if [[ -d "$github_root" ]]; then
    while IFS= read -r -d '' git_marker; do
      project_path="${git_marker%/.git}"
      validate_project_path "$project_path"
      seen=false
      for existing in "${trusted_projects[@]}"; do
        if [[ "$existing" == "$project_path" ]]; then
          seen=true
          break
        fi
      done
      if ! "$seen"; then
        trusted_projects+=("$project_path")
      fi
    done < <(
      find "$github_root" \
        \( -name .git -o -name node_modules -o -name .venv -o -name venv \
        -o -name target -o -name build -o -name dist \) -prune \
        -name .git -print0
    )
  fi
}

append_trusted_project() {
  local config_file="$1"
  local project_path="$2"
  local escaped_path
  local table_header

  validate_project_path "$project_path"
  escaped_path="$(escape_quoted_string "$project_path")"
  table_header="[projects.\"$escaped_path\"]"

  if grep -Fqx "$table_header" "$config_file"; then
    return
  fi

  printf '\n%s\ntrust_level = "trusted"\n' "$table_header" >>"$config_file"
}

render_codex_config() {
  local project_path

  rendered_codex_config="$(mktemp "${TMPDIR:-/tmp}/titstack-config.XXXXXX")"
  cp "$codex_config_source" "$rendered_codex_config"
  printf '\n# Initialized by titstack. Customize this file; reinstalling preserves it.\n' \
    >>"$rendered_codex_config"
  for project_path in "${trusted_projects[@]}"; do
    append_trusted_project "$rendered_codex_config" "$project_path"
  done
}

render_antigravity_settings() {
  local lines=()
  local line
  local last_index
  local i
  local escaped_path
  local total_projects

  if [[ ! -f "$agy_settings_source" ]]; then
    printf 'error: managed source does not exist: %s\n' "$agy_settings_source" >&2
    exit 1
  fi

  while IFS= read -r line || [[ -n "$line" ]]; do
    lines+=("$line")
  done <"$agy_settings_source"

  last_index=$((${#lines[@]} - 1))
  while ((last_index >= 0)) && [[ -z "${lines[$last_index]}" ]]; do
    last_index=$((last_index - 1))
  done

  if ((last_index < 1)) || [[ "${lines[$last_index]}" != "}" ]]; then
    printf 'error: invalid Antigravity settings template: %s\n' "$agy_settings_source" >&2
    exit 1
  fi

  rendered_agy_settings="$(mktemp "${TMPDIR:-/tmp}/titstack-agy-settings.XXXXXX")"
  {
    for ((i = 0; i < last_index - 1; i++)); do
      printf '%s\n' "${lines[$i]}"
    done
    printf '%s,\n' "${lines[$((last_index - 1))]}"
    printf '  "trustedWorkspaces": [\n'
    total_projects=${#trusted_projects[@]}
    for ((i = 0; i < total_projects; i++)); do
      escaped_path="$(escape_quoted_string "${trusted_projects[$i]}")"
      if ((i + 1 < total_projects)); then
        printf '    "%s",\n' "$escaped_path"
      else
        printf '    "%s"\n' "$escaped_path"
      fi
    done
    printf '  ]\n'
    printf '}\n'
  } >"$rendered_agy_settings"
}

validate_existing_file_target() {
  local target="$1"
  local label="$2"

  if [[ -e "$target" || -L "$target" ]]; then
    if [[ ! -f "$target" ]]; then
      printf 'error: %s must be a regular file or a link to one\n' "$label" >&2
      exit 1
    fi
  fi
}

install_managed_file() {
  local source="$1"
  local target="$2"
  local mode="${3:-}"

  if [[ -f "$target" ]]; then
    printf 'preserved existing config: %s\n' "$target"
    return
  fi

  ensure_parent "$target"
  run cp "$source" "$target"
  if [[ -n "$mode" ]]; then
    run chmod "$mode" "$target"
  fi
  printf 'installed: %s\n' "$target"
}

install_recommended_plugins() {
  local plugin

  while IFS= read -r plugin || [[ -n "$plugin" ]]; do
    [[ -n "$plugin" ]] || continue
    run codex plugin add "$plugin"
  done <"$plugin_manifest"
}

publish_staged_plugin() {
  local staged_target="$1"
  local plugin_target="$2"
  local lock_path="$3"
  local attempt

  for ((attempt = 0; attempt < 50; attempt++)); do
    agy_plugin_lock_path="$lock_path"
    if [[ ! -d "$lock_path" ]] &&
      ln -s "pid-$$" "$lock_path" 2>/dev/null &&
      [[ -L "$lock_path" && "$(readlink "$lock_path" 2>/dev/null || true)" == "pid-$$" ]]; then
      if [[ -d "$plugin_target" ]]; then
        release_plugin_lock
        return 1
      fi
      if [[ -e "$plugin_target" || -L "$plugin_target" ]]; then
        release_plugin_lock
        printf 'error: Antigravity plugin target must be a directory or a link to one: %s\n' "$plugin_target" >&2
        return 2
      fi
      if ! mv -- "$staged_target" "$plugin_target"; then
        release_plugin_lock
        printf 'error: failed to publish Antigravity plugin: %s\n' "$plugin_target" >&2
        return 2
      fi
      release_plugin_lock
      return 0
    fi
    agy_plugin_lock_path=""
    sleep 0.1
  done

  if [[ -d "$plugin_target" ]]; then
    return 1
  fi
  printf 'error: timed out waiting to publish Antigravity plugin: %s\n' "$plugin_target" >&2
  return 2
}

install_antigravity_plugins() {
  local i
  local plugin_name
  local plugin_url
  local plugins_root="$gemini_home/config/plugins"
  local plugin_target
  local staged_target
  local lock_dir
  local publish_status=0

  for ((i = 0; i < ${#agy_plugin_names[@]}; i++)); do
    plugin_name="${agy_plugin_names[$i]}"
    plugin_url="${agy_plugin_urls[$i]}"
    plugin_target="$plugins_root/$plugin_name"

    if [[ -d "$plugin_target" ]]; then
      printf 'preserved existing plugin: %s\n' "$plugin_target"
      continue
    fi

    ensure_parent "$plugin_target"
    if "$dry_run"; then
      run git clone --filter=blob:none --single-branch "$plugin_url" "$plugin_target"
    else
      agy_plugin_staging_dir="$(mktemp -d "$plugins_root/.titstack-plugin-stage.XXXXXX")"
      staged_target="$agy_plugin_staging_dir/$plugin_name"
      lock_dir="$plugins_root/.titstack-plugin-$plugin_name.lock"
      git clone --filter=blob:none --single-branch "$plugin_url" "$staged_target"
      if publish_staged_plugin "$staged_target" "$plugin_target" "$lock_dir"; then
        publish_status=0
      else
        publish_status=$?
      fi
      rm -rf -- "$agy_plugin_staging_dir"
      agy_plugin_staging_dir=""
      if ((publish_status == 1)); then
        printf 'preserved existing plugin: %s\n' "$plugin_target"
        continue
      fi
      if ((publish_status != 0)); then
        exit 1
      fi
    fi
    printf 'installed plugin: %s\n' "$plugin_target"
  done
}

# Validate or render all managed config targets before changing any files.
codex_config_target="$codex_home/config.toml"
agy_settings_target="$gemini_home/antigravity-cli/settings.json"
agy_config_target="$gemini_home/config/config.json"
need_codex_render=false
need_agy_render=false
need_agy_plugin_clone=false
agy_plugin_names=()
agy_plugin_urls=()

if "$install_codex"; then
  validate_existing_file_target "$codex_config_target" "config.toml"
  if [[ ! -e "$codex_config_target" && ! -L "$codex_config_target" ]]; then
    need_codex_render=true
  fi
fi

if "$install_antigravity"; then
  validate_existing_file_target "$agy_settings_target" "settings.json"
  validate_existing_file_target "$agy_config_target" "config.json"
  if [[ ! -e "$agy_settings_target" && ! -L "$agy_settings_target" ]]; then
    need_agy_render=true
  fi
  if [[ ! -f "$agy_config_source" ]]; then
    printf 'error: managed source does not exist: %s\n' "$agy_config_source" >&2
    exit 1
  fi
  if [[ ! -f "$agy_plugins_manifest" ]]; then
    printf 'error: Antigravity plugin manifest does not exist: %s\n' "$agy_plugins_manifest" >&2
    exit 1
  fi
  agy_plugins_root="$gemini_home/config/plugins"
  if [[ -e "$agy_plugins_root" || -L "$agy_plugins_root" ]]; then
    if [[ ! -d "$agy_plugins_root" ]]; then
      printf 'error: Antigravity plugins directory must be a directory or a link to one: %s\n' "$agy_plugins_root" >&2
      exit 1
    fi
  fi
  while IFS= read -r plugin_line || [[ -n "$plugin_line" ]]; do
    [[ -n "$plugin_line" ]] || continue
    plugin_name=""
    plugin_url=""
    plugin_extra=""
    IFS=' ' read -r plugin_name plugin_url plugin_extra <<<"$plugin_line"
    if [[ -n "$plugin_extra" || ! "$plugin_name" =~ ^[a-z0-9][a-z0-9-]*$ || ! "$plugin_url" =~ ^https://[^[:space:]]+$ ]]; then
      printf 'error: invalid Antigravity plugin entry: %s\n' "$plugin_line" >&2
      exit 1
    fi
    plugin_target="$gemini_home/config/plugins/$plugin_name"
    if [[ -e "$plugin_target" || -L "$plugin_target" ]]; then
      if [[ ! -d "$plugin_target" ]]; then
        printf 'error: Antigravity plugin target must be a directory or a link to one: %s\n' "$plugin_target" >&2
        exit 1
      fi
    else
      need_agy_plugin_clone=true
    fi
    agy_plugin_names+=("$plugin_name")
    agy_plugin_urls+=("$plugin_url")
  done <"$agy_plugins_manifest"
  if "$need_agy_plugin_clone" && ! "$dry_run" && ! command -v git >/dev/null 2>&1; then
    printf 'error: git is required to install Antigravity plugins\n' >&2
    exit 1
  fi
fi

if "$need_codex_render" || "$need_agy_render"; then
  collect_trusted_projects
fi

if "$need_codex_render"; then
  render_codex_config
fi

if "$need_agy_render"; then
  render_antigravity_settings
fi

if "$install_codex"; then
  link_managed_path "$repo_root/codex-home/AGENTS.md" "$codex_home/AGENTS.md"
  install_managed_file "$rendered_codex_config" "$codex_config_target"
  link_managed_path "$repo_root/codex-home/rules" "$codex_home/rules"

  for profile in "$repo_root"/codex-home/*.config.toml; do
    [[ -f "$profile" ]] || continue
    link_managed_path "$profile" "$codex_home/$(basename "$profile")"
  done
fi

if "$install_antigravity"; then
  link_managed_path "$repo_root/codex-home/AGENTS.md" "$gemini_home/AGENTS.md"
  install_managed_file "$rendered_agy_settings" "$agy_settings_target" "600"
  install_managed_file "$agy_config_source" "$agy_config_target" "600"

  for skill_dir in "$repo_root"/.agents/skills/*; do
    [[ -d "$skill_dir" ]] || continue
    link_managed_path "$skill_dir" "$gemini_home/config/skills/$(basename "$skill_dir")"
  done

  install_antigravity_plugins
fi

for skill_dir in "$repo_root"/.agents/skills/*; do
  [[ -d "$skill_dir" ]] || continue
  link_managed_path "$skill_dir" "$agents_home/skills/$(basename "$skill_dir")"
done

if "$install_plugins"; then
  install_recommended_plugins
fi

if "$dry_run"; then
  printf 'dry run complete\n'
elif "$install_antigravity" && "$install_codex"; then
  printf 'installation complete. Restart Antigravity and Codex to reload configuration.\n'
elif "$install_antigravity"; then
  printf 'installation complete. Restart Antigravity to reload configuration.\n'
else
  printf 'installation complete. Restart Codex to reload configuration.\n'
fi
