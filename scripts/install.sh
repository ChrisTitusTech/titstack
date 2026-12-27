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
agy_cli_install_url="https://antigravity.google/cli/install.sh"
agy_getting_started_url="https://antigravity.google/docs/getting-started.md"
codex_config_source="$repo_root/codex-home/config.toml"
agy_settings_source="$repo_root/antigravity-home/settings.json"
agy_config_source="$repo_root/antigravity-home/config.json"
github_root="$HOME/github"
rendered_codex_config=""
rendered_agy_settings=""
agy_plugin_staging_dir=""
agy_plugin_lock_path=""
agy_cli_installer_script=""
agy_app_staging_dir=""
agy_app_mount_dir=""
agy_desktop_tmp_file=""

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
  if [[ -n "$agy_cli_installer_script" && -f "$agy_cli_installer_script" ]]; then
    rm -f -- "$agy_cli_installer_script"
  fi
  if [[ -n "$agy_app_mount_dir" && -d "$agy_app_mount_dir" ]]; then
    if command -v hdiutil >/dev/null 2>&1 && hdiutil detach "$agy_app_mount_dir" -quiet 2>/dev/null; then
      agy_app_mount_dir=""
    fi
  fi
  if [[ -z "$agy_app_mount_dir" && -n "$agy_app_staging_dir" && -d "$agy_app_staging_dir" ]]; then
    rm -rf -- "$agy_app_staging_dir"
  fi
  if [[ -n "$agy_desktop_tmp_file" && -f "$agy_desktop_tmp_file" ]]; then
    rm -f -- "$agy_desktop_tmp_file"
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

fetch_url() {
  local url="$1"
  local destination="$2"

  if command -v curl >/dev/null 2>&1; then
    curl -fsSL -o "$destination" "$url"
  elif command -v wget >/dev/null 2>&1; then
    wget -q -O "$destination" "$url"
  else
    printf 'error: curl or wget is required to download %s\n' "$url" >&2
    exit 1
  fi
}

detect_antigravity_cli() {
  local detected=""

  if detected="$(command -v agy 2>/dev/null)" && [[ -f "$detected" && -x "$detected" ]]; then
    printf '%s\n' "$detected"
    return 0
  fi

  if [[ -f "$HOME/.local/bin/agy" && -x "$HOME/.local/bin/agy" ]]; then
    printf '%s\n' "$HOME/.local/bin/agy"
    return 0
  fi

  return 1
}

is_antigravity_ide_binary() {
  local candidate="$1"
  local resolved=""
  local bin_dir=""
  local parent_dir=""

  if resolved="$(resolve_path "$candidate" 2>/dev/null)"; then
    candidate="$resolved"
  fi
  bin_dir="$(dirname "$candidate")"
  parent_dir="$(dirname "$bin_dir")"

  [[ -f "$bin_dir/resources/app/product.json" || -f "$parent_dir/resources/app/product.json" ]]
}

is_complete_macos_app_bundle() {
  local bundle="$1"

  [[ -d "$bundle" ]] && {
    [[ -f "$bundle/Contents/MacOS/Antigravity" && -x "$bundle/Contents/MacOS/Antigravity" ]] ||
      [[ -f "$bundle/Contents/MacOS/antigravity" && -x "$bundle/Contents/MacOS/antigravity" ]]
  }
}

split_shell_words() {
  local input="$1"
  local len="${#input}"
  local i=0
  local ch=""
  local next=""
  local token=""
  local in_token=false
  local quote=""

  parsed_words=()
  while ((i < len)); do
    ch="${input:i:1}"
    if [[ -n "$quote" ]]; then
      if [[ "$quote" == "'" ]]; then
        if [[ "$ch" == "'" ]]; then
          quote=""
        else
          token+="$ch"
        fi
      else
        if [[ "$ch" == '"' ]]; then
          quote=""
        elif [[ "$ch" == "\\" && $((i + 1)) -lt len ]]; then
          next="${input:i+1:1}"
          case "$next" in
            '"' | "\\" | '$' | '`')
              token+="$next"
              i=$((i + 1))
              ;;
            $'\n')
              i=$((i + 1))
              ;;
            *)
              token+="$ch"
              ;;
          esac
        else
          token+="$ch"
        fi
      fi
    else
      case "$ch" in
        ' ' | $'\t' | $'\n')
          if "$in_token"; then
            parsed_words+=("$token")
            token=""
            in_token=false
          fi
          ;;
        "'" | '"')
          quote="$ch"
          in_token=true
          ;;
        "\\")
          if ((i + 1 < len)); then
            next="${input:i+1:1}"
            if [[ "$next" == $'\n' ]]; then
              i=$((i + 1))
            else
              in_token=true
              token+="$next"
              i=$((i + 1))
            fi
          else
            in_token=true
            token+="\\"
          fi
          ;;
        *)
          token+="$ch"
          in_token=true
          ;;
      esac
    fi
    i=$((i + 1))
  done

  if [[ -n "$quote" ]]; then
    parsed_words=()
    return 1
  fi
  if "$in_token"; then
    parsed_words+=("$token")
  fi
  return 0
}

brew_antigravity_appimage_path() {
  local appimage_dir="$HOME/Applications"
  local parsed_words=()
  local i
  local parsed_dir=""
  local tilde='~'

  if [[ -n "${HOMEBREW_CASK_OPTS:-}" ]] && split_shell_words "$HOMEBREW_CASK_OPTS"; then
    for ((i = 0; i < ${#parsed_words[@]}; i++)); do
      if [[ "${parsed_words[$i]}" == --appimagedir=* ]]; then
        parsed_dir="${parsed_words[$i]#--appimagedir=}"
      fi
    done
    if [[ -n "$parsed_dir" ]]; then
      appimage_dir="$parsed_dir"
    fi
  fi

  if [[ "$appimage_dir" == "$tilde" ]]; then
    appimage_dir="$HOME"
  elif [[ "$appimage_dir" == "$tilde/"* ]]; then
    appimage_dir="$HOME/${appimage_dir#"$tilde"/}"
  fi

  printf '%s/Antigravity.AppImage\n' "${appimage_dir%/}"
}

brew_installed_antigravity_appimage_path() {
  local brew_json=""
  local candidate=""
  local py_cmd=""

  command -v brew >/dev/null 2>&1 || return 1
  brew_json="$(HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_ENV_HINTS=1 brew info --cask --json=v2 antigravity 2>/dev/null)" || return 1
  [[ -n "$brew_json" ]] || return 1

  for candidate in python3 python; do
    if command -v "$candidate" >/dev/null 2>&1; then
      py_cmd="$candidate"
      break
    fi
  done

  if [[ -n "$py_cmd" ]]; then
    "$py_cmd" -c 'import json, sys
try:
    data = json.load(sys.stdin)
except Exception:
    raise SystemExit(1)
for cask in data.get("casks") or []:
    if not cask.get("installed"):
        continue
    for artifact in cask.get("artifacts") or []:
        if isinstance(artifact, dict) and "app_image" in artifact:
            target = artifact.get("target")
            if isinstance(target, str) and target:
                print(target)
                raise SystemExit(0)
raise SystemExit(1)
' <<<"$brew_json" 2>/dev/null
    return $?
  fi

  if command -v jq >/dev/null 2>&1; then
    jq -er 'first(.casks[]? | select((.installed | type) == "string" and (.installed | length) > 0) | .artifacts[]? | select(type == "object" and has("app_image")) | .target | select(type == "string" and length > 0))' <<<"$brew_json" 2>/dev/null
    return $?
  fi

  return 1
}

detect_antigravity_app() {
  local host_os
  local detected=""
  local candidate
  local candidate_name
  local brew_appimage_path=""
  local brew_installed_path=""

  host_os="$(uname -s)"
  case "$host_os" in
    Darwin)
      for candidate in "/Applications/Antigravity.app" "$HOME/Applications/Antigravity.app"; do
        if is_complete_macos_app_bundle "$candidate"; then
          printf '%s\n' "$candidate"
          return 0
        fi
      done
      ;;
    Linux)
      brew_appimage_path="$(brew_antigravity_appimage_path)"
      for candidate_name in antigravity-app antigravity; do
        if detected="$(command -v "$candidate_name" 2>/dev/null)" &&
          [[ -f "$detected" && -x "$detected" ]] &&
          { [[ "$candidate_name" == "antigravity-app" ]] || ! is_antigravity_ide_binary "$detected"; }; then
          printf '%s\n' "$detected"
          return 0
        fi
      done
      for candidate in \
        "$brew_appimage_path" \
        "$HOME/Applications/Antigravity.AppImage" \
        "$HOME/.local/bin/antigravity-app" \
        "$HOME/.local/bin/antigravity" \
        "$HOME/.local/share/antigravity/antigravity-app" \
        "$HOME/.local/share/antigravity/antigravity" \
        "$HOME/.local/share/antigravity/Antigravity" \
        "/opt/antigravity/antigravity-app" \
        "/opt/antigravity/antigravity" \
        "/opt/Antigravity/antigravity-app" \
        "/opt/Antigravity/antigravity" \
        "/opt/Antigravity/Antigravity"; do
        if [[ -f "$candidate" && -x "$candidate" ]] &&
          { [[ "$candidate" == *.AppImage || "$candidate" == */antigravity-app ]] || ! is_antigravity_ide_binary "$candidate"; }; then
          printf '%s\n' "$candidate"
          return 0
        fi
      done
      if brew_installed_path="$(brew_installed_antigravity_appimage_path)" &&
        [[ -f "$brew_installed_path" && -x "$brew_installed_path" ]]; then
        printf '%s\n' "$brew_installed_path"
        return 0
      fi
      ;;
  esac

  return 1
}

resolve_antigravity_app_platform() {
  local host_os
  local host_arch

  host_os="$(uname -s)"
  host_arch="$(uname -m)"

  case "$host_os:$host_arch" in
    Linux:x86_64 | Linux:amd64)
      printf 'linux-x64 Antigravity.tar.gz\n'
      ;;
    Linux:arm64 | Linux:aarch64)
      printf 'linux-arm Antigravity.tar.gz\n'
      ;;
    Darwin:arm64 | Darwin:aarch64)
      printf 'darwin-arm Antigravity.dmg\n'
      ;;
    Darwin:x86_64 | Darwin:amd64)
      printf 'darwin-x64 Antigravity.dmg\n'
      ;;
    *)
      return 1
      ;;
  esac
}

escape_desktop_string() {
  local value="$1"
  value="${value//\\/\\\\}"
  printf '%s' "$value"
}

escape_desktop_exec_path() {
  local value="$1"
  value="${value//\\/\\\\}"
  value="${value//\"/\\\"}"
  value="${value//\$/\\\$}"
  value="${value//\`/\\\`}"
  value="${value//\\/\\\\}"
  value="${value//%/%%}"
  printf '%s' "$value"
}

install_antigravity_desktop_icon() {
  local install_dir="$1"
  local ico_path="$install_dir/resources/app.asar.unpacked/icon.ico"
  local png_path="$install_dir/antigravity.png"
  local candidate=""
  local py_cmd=""

  [[ -f "$ico_path" ]] || return 1

  for candidate in python3 python; do
    if command -v "$candidate" >/dev/null 2>&1; then
      py_cmd="$candidate"
      break
    fi
  done

  if [[ -n "$py_cmd" ]]; then
    if "$py_cmd" - "$ico_path" "$png_path" <<'PY'
import pathlib
import struct
import sys

data = pathlib.Path(sys.argv[1]).read_bytes()
if len(data) < 6:
    raise SystemExit(1)
_, ico_type, count = struct.unpack_from("<HHH", data, 0)
if ico_type != 1 or count < 1 or len(data) < 6 + count * 16:
    raise SystemExit(1)
best = None
for i in range(count):
    w, h, _, _, _, _, size, offset = struct.unpack_from("<BBBBHHII", data, 6 + i * 16)
    end = offset + size
    if end > len(data):
        continue
    chunk = data[offset:end]
    if chunk.startswith(b"\x89PNG\r\n\x1a\n"):
        dim = max(w or 256, h or 256)
        if best is None or dim > best[0]:
            best = (dim, chunk)
if best is None:
    raise SystemExit(1)
pathlib.Path(sys.argv[2]).write_bytes(best[1])
PY
    then
      printf '%s\n' "$png_path"
      return 0
    fi
  fi

  printf '%s\n' "$ico_path"
  return 0
}

install_antigravity_cli() {
  local existing_cli=""
  local installed_cli=""

  if existing_cli="$(detect_antigravity_cli)"; then
    printf 'already installed: Antigravity CLI (%s)\n' "$existing_cli"
    return
  fi

  if "$dry_run"; then
    printf '+ curl -fsSL %q | bash\n' "$agy_cli_install_url"
    printf 'would install: Antigravity CLI\n'
    return
  fi

  if [[ -e "$HOME/.local/bin/agy" || -L "$HOME/.local/bin/agy" ]]; then
    printf 'error: refusing to replace non-executable %s\n' "$HOME/.local/bin/agy" >&2
    exit 1
  fi

  agy_cli_installer_script="$(mktemp "${TMPDIR:-/tmp}/titstack-agy-cli-install.XXXXXX")"
  fetch_url "$agy_cli_install_url" "$agy_cli_installer_script"
  bash "$agy_cli_installer_script"
  rm -f -- "$agy_cli_installer_script"
  agy_cli_installer_script=""
  if ! installed_cli="$(detect_antigravity_cli)"; then
    printf 'error: Antigravity CLI installer completed but agy was not detected\n' >&2
    exit 1
  fi
  printf 'installed: Antigravity CLI (%s)\n' "$installed_cli"
}

install_antigravity_app() {
  local existing_app=""
  local host_os
  local platform_info
  local platform_dir
  local asset_name
  local target_apps_dir
  local getting_started_doc
  local download_url
  local archive_path
  local extract_dir
  local extracted_bin=""
  local candidate
  local candidate_name
  local extracted_dir
  local bin_name
  local install_dir
  local desktop_entry

  if existing_app="$(detect_antigravity_app)"; then
    printf 'already installed: Antigravity App (%s)\n' "$existing_app"
    return
  fi

  host_os="$(uname -s)"
  if ! platform_info="$(resolve_antigravity_app_platform)"; then
    printf 'error: unsupported platform for Antigravity App automatic install (%s %s); download manually from https://antigravity.google/download\n' \
      "$host_os" "$(uname -m)" >&2
    exit 1
  fi
  IFS=' ' read -r platform_dir asset_name <<<"$platform_info"

  if [[ "$host_os" == "Linux" ]] && command -v brew >/dev/null 2>&1; then
    run brew install --cask antigravity
    if "$dry_run"; then
      printf 'would install: Antigravity App\n'
      return
    fi
    if ! existing_app="$(detect_antigravity_app)"; then
      printf 'error: Homebrew installed Antigravity cask, but the app was not detected\n' >&2
      exit 1
    fi
    printf 'installed: Antigravity App (%s)\n' "$existing_app"
    return
  fi

  if "$dry_run"; then
    if [[ "$host_os" == "Darwin" ]]; then
      target_apps_dir="$HOME/Applications"
      printf '+ fetch latest Antigravity App (%s/%s) from %s and install to %s/Antigravity.app\n' \
        "$platform_dir" "$asset_name" "$agy_getting_started_url" "$target_apps_dir"
    else
      printf '+ fetch latest Antigravity App (%s/%s) from %s and install to %s\n' \
        "$platform_dir" "$asset_name" "$agy_getting_started_url" "$HOME/.local/share/antigravity"
    fi
    printf 'would install: Antigravity App\n'
    return
  fi

  agy_app_staging_dir="$(mktemp -d "${TMPDIR:-/tmp}/titstack-agy-app.XXXXXX")"
  getting_started_doc="$agy_app_staging_dir/getting-started.md"
  fetch_url "$agy_getting_started_url" "$getting_started_doc"

  local asset_regex="${asset_name//./\\.}"
  download_url="$(
    grep -m 1 -Eo "https://storage\.googleapis\.com/antigravity-public/antigravity-hub/[^)\"'[:space:]]+/${platform_dir}/${asset_regex}" \
      "$getting_started_doc" || true
  )"
  if [[ -z "$download_url" ]]; then
    printf 'error: could not resolve Antigravity App download URL for %s/%s from %s\n' \
      "$platform_dir" "$asset_name" "$agy_getting_started_url" >&2
    exit 1
  fi

  archive_path="$agy_app_staging_dir/$asset_name"
  fetch_url "$download_url" "$archive_path"

  if [[ "$host_os" == "Darwin" ]]; then
    local mount_dir="$agy_app_staging_dir/mount"
    mkdir -p "$mount_dir"
    hdiutil attach "$archive_path" -nobrowse -readonly -mountpoint "$mount_dir" >/dev/null
    agy_app_mount_dir="$mount_dir"
    if ! is_complete_macos_app_bundle "$agy_app_mount_dir/Antigravity.app"; then
      printf 'error: complete Antigravity.app bundle not found in downloaded disk image\n' >&2
      exit 1
    fi
    target_apps_dir="$HOME/Applications"
    if [[ -e "$target_apps_dir/Antigravity.app" || -L "$target_apps_dir/Antigravity.app" ]]; then
      printf 'error: incomplete Antigravity.app already exists at %s/Antigravity.app\n' "$target_apps_dir" >&2
      exit 1
    fi
    mkdir -p "$target_apps_dir"
    if ! cp -R "$agy_app_mount_dir/Antigravity.app" "$target_apps_dir/Antigravity.app"; then
      rm -rf -- "$target_apps_dir/Antigravity.app"
      printf 'error: failed to copy Antigravity.app to %s\n' "$target_apps_dir" >&2
      exit 1
    fi
    if hdiutil detach "$agy_app_mount_dir" -quiet; then
      agy_app_mount_dir=""
    fi
    printf 'installed: Antigravity App (%s/Antigravity.app)\n' "$target_apps_dir"
  else
    extract_dir="$agy_app_staging_dir/extract"
    mkdir -p "$extract_dir"
    tar -xzf "$archive_path" -C "$extract_dir"
    for candidate_name in antigravity-app antigravity Antigravity; do
      while IFS= read -r -d '' candidate; do
        extracted_bin="$candidate"
        break 2
      done < <(find "$extract_dir" -maxdepth 2 -type f -name "$candidate_name" -print0)
    done
    if [[ -z "$extracted_bin" ]]; then
      printf 'error: Antigravity executable not found in downloaded archive\n' >&2
      exit 1
    fi
    extracted_dir="$(dirname "$extracted_bin")"
    bin_name="$(basename "$extracted_bin")"
    chmod +x "$extracted_bin"
    install_dir="$HOME/.local/share/antigravity"
    if [[ -e "$install_dir" || -L "$install_dir" ]]; then
      printf 'error: Antigravity App target directory already exists without an executable: %s\n' "$install_dir" >&2
      exit 1
    fi
    mkdir -p "$(dirname "$install_dir")" "$HOME/.local/bin" "$HOME/.local/share/applications"
    if [[ -e "$HOME/.local/bin/antigravity" || -L "$HOME/.local/bin/antigravity" ]]; then
      printf 'error: refusing to replace existing %s\n' "$HOME/.local/bin/antigravity" >&2
      exit 1
    fi
    mv "$extracted_dir" "$install_dir"
    if ! ln -s "$install_dir/$bin_name" "$HOME/.local/bin/antigravity"; then
      rm -rf -- "$install_dir"
      printf 'error: failed to create launcher symlink %s\n' "$HOME/.local/bin/antigravity" >&2
      exit 1
    fi
    desktop_entry="$HOME/.local/share/applications/antigravity.desktop"
    if [[ ! -e "$desktop_entry" && ! -L "$desktop_entry" ]]; then
      local icon_path=""
      local escaped_exec_path
      local escaped_icon_path=""
      if icon_path="$(install_antigravity_desktop_icon "$install_dir")"; then
        :
      else
        icon_path=""
      fi
      escaped_exec_path="$(escape_desktop_exec_path "$HOME/.local/bin/antigravity")"
      if [[ -n "$icon_path" ]]; then
        escaped_icon_path="$(escape_desktop_string "$icon_path")"
      fi
      if ! {
        printf '[Desktop Entry]\n'
        printf 'Name=Antigravity\n'
        printf 'Comment=Google Antigravity Desktop App\n'
        printf 'Exec="%s" %%U\n' "$escaped_exec_path"
        if [[ -n "$escaped_icon_path" ]]; then
          printf 'Icon=%s\n' "$escaped_icon_path"
        fi
        printf 'Terminal=false\n'
        printf 'Type=Application\n'
        printf 'Categories=Development;\n'
      } >"$desktop_entry"; then
        rm -f -- "$desktop_entry" "$HOME/.local/bin/antigravity"
        rm -rf -- "$install_dir"
        printf 'error: failed to write desktop entry %s\n' "$desktop_entry" >&2
        exit 1
      fi
    fi
    printf 'installed: Antigravity App (%s)\n' "$HOME/.local/bin/antigravity"
  fi

  if [[ -z "$agy_app_mount_dir" ]]; then
    rm -rf -- "$agy_app_staging_dir"
    agy_app_staging_dir=""
  fi
}

has_antigravity_plugin() {
  local target_name="$1"
  local i

  for ((i = 0; i < ${#agy_plugin_names[@]}; i++)); do
    if [[ "${agy_plugin_names[$i]}" == "$target_name" ]]; then
      return 0
    fi
  done
  return 1
}

patch_desktop_exec_for_cdp() {
  local desktop_file="$1"
  local line
  local trimmed
  local prefix
  local body
  local before
  local after
  local len
  local pos
  local ch
  local tok_start
  local quote
  local is_quoted
  local unquoted
  local tok_starts=()
  local tok_values=()
  local tok_quoted=()
  local saw_env
  local skip_next
  local bin_idx
  local exec_bin
  local has_cdp
  local insert_at
  local first_field_code_idx
  local orig_mode=""
  local i
  local changed=false
  local output_lines=()

  [[ -f "$desktop_file" && ! -L "$desktop_file" ]] || return 0

  while IFS= read -r line || [[ -n "$line" ]]; do
    if [[ "$line" =~ ^([[:space:]]*Exec[[:space:]]*=)(.*)$ ]]; then
      prefix="${BASH_REMATCH[1]}"
      body="${BASH_REMATCH[2]}"
      trimmed="${body#"${body%%[![:space:]]*}"}"
      trimmed="${trimmed%"${trimmed##*[![:space:]]}"}"

      tok_starts=()
      tok_values=()
      tok_quoted=()
      len=${#trimmed}
      pos=0
      while ((pos < len)); do
        while ((pos < len)) && [[ "${trimmed:pos:1}" == [[:space:]] ]]; do
          pos=$((pos + 1))
        done
        ((pos < len)) || break
        tok_start=$pos
        quote=""
        is_quoted=false
        unquoted=""
        while ((pos < len)); do
          ch="${trimmed:pos:1}"
          if [[ "$quote" == '"' ]]; then
            if [[ "$ch" == "\\" ]] && ((pos + 1 < len)); then
              pos=$((pos + 1))
              unquoted+="${trimmed:pos:1}"
              pos=$((pos + 1))
            elif [[ "$ch" == '"' ]]; then
              quote=""
              pos=$((pos + 1))
            else
              unquoted+="$ch"
              pos=$((pos + 1))
            fi
          elif [[ "$quote" == "'" ]]; then
            if [[ "$ch" == "'" ]]; then
              quote=""
              pos=$((pos + 1))
            else
              unquoted+="$ch"
              pos=$((pos + 1))
            fi
          else
            if [[ "$ch" == [[:space:]] ]]; then
              break
            elif [[ "$ch" == '"' || "$ch" == "'" ]]; then
              quote="$ch"
              is_quoted=true
              pos=$((pos + 1))
            elif [[ "$ch" == "\\" ]] && ((pos + 1 < len)); then
              is_quoted=true
              pos=$((pos + 1))
              unquoted+="${trimmed:pos:1}"
              pos=$((pos + 1))
            else
              unquoted+="$ch"
              pos=$((pos + 1))
            fi
          fi
        done
        tok_starts+=("$tok_start")
        tok_values+=("$unquoted")
        tok_quoted+=("$is_quoted")
      done

      saw_env=false
      skip_next=false
      bin_idx=-1
      exec_bin=""
      for ((i = 0; i < ${#tok_values[@]}; i++)); do
        unquoted="${tok_values[$i]}"
        if "$skip_next"; then
          skip_next=false
          continue
        fi
        if ! "$saw_env" && { [[ "$unquoted" == "env" || "$unquoted" == */env ]]; }; then
          saw_env=true
          continue
        fi
        if "$saw_env"; then
          if [[ "$unquoted" == "-u" || "$unquoted" == "--unset" || "$unquoted" == "-C" || "$unquoted" == "--chdir" ]]; then
            skip_next=true
            continue
          fi
          if [[ "$unquoted" == "--" ]]; then
            saw_env=false
            continue
          fi
          if [[ "$unquoted" == -* || "$unquoted" =~ ^[A-Za-z_][A-Za-z0-9_]*= ]]; then
            continue
          fi
        fi
        if [[ "$unquoted" != -* ]]; then
          bin_idx=$i
          exec_bin="$unquoted"
        fi
        break
      done

      if [[ -n "$exec_bin" && "$exec_bin" != */* ]]; then
        exec_bin="$(type -P -- "$exec_bin" 2>/dev/null || true)"
      fi

      has_cdp=false
      if ((bin_idx >= 0)); then
        for ((i = bin_idx + 1; i < ${#tok_values[@]}; i++)); do
          unquoted="${tok_values[$i]}"
          if [[ "$unquoted" == "--" ]]; then
            break
          fi
          if [[ "$unquoted" == "--remote-debugging-port" || "$unquoted" == --remote-debugging-port=* ]]; then
            has_cdp=true
            break
          fi
        done
      fi

      if ((bin_idx >= 0)) &&
        [[ "$trimmed" != *antigravity-ide* ]] &&
        { [[ -z "$exec_bin" ]] || ! is_antigravity_ide_binary "$exec_bin"; } &&
        ! "$has_cdp"; then
        insert_at=-1
        for ((i = bin_idx + 1; i < ${#tok_values[@]}; i++)); do
          if [[ "${tok_values[$i]}" == "--" ]]; then
            insert_at="${tok_starts[$i]}"
            break
          fi
        done
        if ((insert_at < 0)); then
          first_field_code_idx=-1
          for ((i = ${#tok_values[@]} - 1; i > bin_idx; i--)); do
            if [[ "${tok_quoted[$i]}" == false && "${tok_values[$i]}" =~ ^%[fFuUdDnNickvm]$ ]]; then
              first_field_code_idx=$i
            else
              break
            fi
          done
          if ((first_field_code_idx >= 0)); then
            insert_at="${tok_starts[$first_field_code_idx]}"
          fi
        fi
        if ((insert_at >= 0)); then
          before="${trimmed:0:insert_at}"
          before="${before%"${before##*[![:space:]]}"}"
          after="${trimmed:insert_at}"
          line="${prefix}${before} --remote-debugging-port=0 ${after}"
        else
          line="${prefix}${trimmed} --remote-debugging-port=0"
        fi
        changed=true
      fi
    fi
    output_lines+=("$line")
  done <"$desktop_file"

  if ! "$changed"; then
    return 0
  fi

  if "$dry_run"; then
    printf '+ add --remote-debugging-port=0 to %q\n' "$desktop_file"
    printf 'would configure: Antigravity desktop launcher (%s)\n' "$desktop_file"
    return 0
  fi

  if ! orig_mode="$(stat -c '%a' -- "$desktop_file" 2>/dev/null || stat -f '%Lp' -- "$desktop_file" 2>/dev/null)" || [[ -z "$orig_mode" ]]; then
    printf 'error: failed to read mode of desktop entry %s\n' "$desktop_file" >&2
    exit 1
  fi
  agy_desktop_tmp_file="$(mktemp "$(dirname "$desktop_file")/.titstack-desktop.XXXXXX")"
  if ! cp -p -- "$desktop_file" "$agy_desktop_tmp_file" ||
    ! chmod u+w -- "$agy_desktop_tmp_file" ||
    ! printf '%s\n' "${output_lines[@]}" >"$agy_desktop_tmp_file" ||
    ! chmod -- "$orig_mode" "$agy_desktop_tmp_file" ||
    ! mv -f -- "$agy_desktop_tmp_file" "$desktop_file"; then
    rm -f -- "$agy_desktop_tmp_file"
    agy_desktop_tmp_file=""
    printf 'error: failed to update desktop entry %s\n' "$desktop_file" >&2
    exit 1
  fi
  agy_desktop_tmp_file=""
  printf 'configured: Antigravity desktop launcher (%s)\n' "$desktop_file"
}

configure_antigravity_desktop_cdp() {
  local apps_dirs=()
  local xdg_data_home=""
  local xdg_apps_dir=""
  local default_apps_dir="${HOME%/}/.local/share/applications"
  local apps_dir
  local desktop_name

  [[ "$(uname -s)" == "Linux" ]] || return 0
  has_antigravity_plugin "usage-monitor" || return 0

  if [[ "${XDG_DATA_HOME:-}" == /* ]]; then
    xdg_data_home="${XDG_DATA_HOME%/}"
    xdg_apps_dir="${xdg_data_home}/applications"
    apps_dirs+=("$xdg_apps_dir")
  fi
  if [[ "$xdg_apps_dir" != "$default_apps_dir" ]]; then
    apps_dirs+=("$default_apps_dir")
  fi

  for apps_dir in "${apps_dirs[@]}"; do
    for desktop_name in antigravity-app.desktop antigravity.desktop; do
      patch_desktop_exec_for_cdp "$apps_dir/$desktop_name"
    done
  done
}

is_supported_node_version() {
  local node_bin="$1"
  local raw_version=""
  local version=""
  local major=""
  local minor=""

  raw_version="$("$node_bin" -v 2>/dev/null || true)"
  raw_version="${raw_version#v}"
  version="${raw_version%%[[:space:]]*}"
  if [[ ! "$version" =~ ^([0-9]+)\.([0-9]+) ]]; then
    return 1
  fi
  major="${BASH_REMATCH[1]}"
  minor="${BASH_REMATCH[2]}"
  ((10#$major > 22 || (10#$major == 22 && 10#$minor >= 5)))
}

install_usage_monitor_runtime() {
  local detected_node=""
  local brew_prefix=""
  local brew_node=""
  local node_version=""

  has_antigravity_plugin "usage-monitor" || return 0

  if detected_node="$(command -v node 2>/dev/null)" && [[ -f "$detected_node" && -x "$detected_node" ]]; then
    if is_supported_node_version "$detected_node"; then
      printf 'already installed: Node.js (%s)\n' "$detected_node"
    else
      node_version="$("$detected_node" -v 2>/dev/null || printf 'unknown')"
      printf 'warning: Node.js 22.5+ is recommended for usage-monitor; found %s (%s)\n' "$node_version" "$detected_node" >&2
    fi
    return 0
  fi

  if command -v brew >/dev/null 2>&1; then
    brew_prefix="$(brew --prefix 2>/dev/null || true)"
    brew_node="$brew_prefix/bin/node"
    if [[ -n "$brew_prefix" && -f "$brew_node" && -x "$brew_node" ]]; then
      if is_supported_node_version "$brew_node"; then
        printf 'already installed: Node.js (%s)\n' "$brew_node"
      else
        node_version="$("$brew_node" -v 2>/dev/null || printf 'unknown')"
        printf 'warning: Node.js 22.5+ is recommended for usage-monitor; found %s (%s)\n' "$node_version" "$brew_node" >&2
      fi
      printf 'warning: add %s/bin to PATH so usage-monitor works in Antigravity CLI\n' "$brew_prefix" >&2
      return 0
    fi
    run brew install node
    if "$dry_run"; then
      printf 'would install: Node.js (for usage-monitor)\n'
      return 0
    fi
    if detected_node="$(command -v node 2>/dev/null)" && [[ -f "$detected_node" && -x "$detected_node" ]]; then
      if is_supported_node_version "$detected_node"; then
        printf 'installed: Node.js (%s)\n' "$detected_node"
      else
        node_version="$("$detected_node" -v 2>/dev/null || printf 'unknown')"
        printf 'warning: Node.js 22.5+ is recommended for usage-monitor; found %s (%s)\n' "$node_version" "$detected_node" >&2
      fi
      return 0
    fi
    if [[ -n "$brew_prefix" && -f "$brew_node" && -x "$brew_node" ]]; then
      if is_supported_node_version "$brew_node"; then
        printf 'installed: Node.js (%s)\n' "$brew_node"
      else
        node_version="$("$brew_node" -v 2>/dev/null || printf 'unknown')"
        printf 'warning: Node.js 22.5+ is recommended for usage-monitor; found %s (%s)\n' "$node_version" "$brew_node" >&2
      fi
      printf 'warning: add %s/bin to PATH so usage-monitor works in Antigravity CLI\n' "$brew_prefix" >&2
      return 0
    fi
    printf 'warning: Homebrew installed node, but node was not detected on PATH; usage-monitor in Antigravity CLI requires Node.js on PATH\n' >&2
    return 0
  fi

  printf 'warning: Node.js (22.5+) was not found on PATH; usage-monitor in Antigravity CLI requires node on PATH\n' >&2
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
  need_agy_cli_install=false
  need_agy_app_install=false
  if ! detect_antigravity_cli >/dev/null; then
    need_agy_cli_install=true
  fi
  if ! detect_antigravity_app >/dev/null; then
    need_agy_app_install=true
  fi
  if { "$need_agy_cli_install" || "$need_agy_app_install"; } && ! "$dry_run"; then
    use_brew_for_agy_app=false
    if "$need_agy_app_install" && [[ "$(uname -s)" == "Linux" ]] && command -v brew >/dev/null 2>&1; then
      use_brew_for_agy_app=true
    fi
    if { "$need_agy_cli_install" || { "$need_agy_app_install" && ! "$use_brew_for_agy_app"; }; } &&
      ! command -v curl >/dev/null 2>&1 && ! command -v wget >/dev/null 2>&1; then
      printf 'error: curl or wget is required to install Antigravity\n' >&2
      exit 1
    fi
    if "$need_agy_cli_install" && { [[ -e "$HOME/.local/bin/agy" || -L "$HOME/.local/bin/agy" ]]; }; then
      printf 'error: refusing to replace non-executable %s\n' "$HOME/.local/bin/agy" >&2
      exit 1
    fi
    if "$need_agy_app_install"; then
      if ! resolve_antigravity_app_platform >/dev/null; then
        printf 'error: unsupported platform for Antigravity App automatic install (%s %s); download manually from https://antigravity.google/download\n' \
          "$(uname -s)" "$(uname -m)" >&2
        exit 1
      fi
      if [[ "$(uname -s)" == "Darwin" ]]; then
        if ! command -v hdiutil >/dev/null 2>&1; then
          printf 'error: hdiutil is required to install Antigravity App on macOS\n' >&2
          exit 1
        fi
        if [[ -e "$HOME/Applications/Antigravity.app" || -L "$HOME/Applications/Antigravity.app" ]]; then
          printf 'error: incomplete Antigravity.app already exists at %s/Applications/Antigravity.app\n' "$HOME" >&2
          exit 1
        fi
      elif "$use_brew_for_agy_app"; then
        brew_appimage_target="$(brew_antigravity_appimage_path)"
        if [[ -e "$brew_appimage_target" || -L "$brew_appimage_target" ]]; then
          printf 'error: Antigravity AppImage already exists without being executable: %s\n' \
            "$brew_appimage_target" >&2
          exit 1
        fi
        if brew_installed_target="$(brew_installed_antigravity_appimage_path)"; then
          if [[ -e "$brew_installed_target" || -L "$brew_installed_target" ]]; then
            printf 'error: Antigravity AppImage already exists without being executable: %s\n' \
              "$brew_installed_target" >&2
          else
            printf 'error: Homebrew reports Antigravity cask is already installed, but %s is missing; run "brew reinstall --cask antigravity"\n' \
              "$brew_installed_target" >&2
          fi
          exit 1
        fi
      else
        if ! command -v tar >/dev/null 2>&1; then
          printf 'error: tar is required to install Antigravity App on Linux\n' >&2
          exit 1
        fi
        if [[ -e "$HOME/.local/share/antigravity" || -L "$HOME/.local/share/antigravity" ]]; then
          printf 'error: Antigravity App target directory already exists without an executable: %s\n' \
            "$HOME/.local/share/antigravity" >&2
          exit 1
        fi
        if [[ -e "$HOME/.local/bin/antigravity" || -L "$HOME/.local/bin/antigravity" ]]; then
          printf 'error: refusing to replace existing %s\n' "$HOME/.local/bin/antigravity" >&2
          exit 1
        fi
      fi
    fi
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

if "$install_antigravity"; then
  install_antigravity_cli
  install_antigravity_app
  configure_antigravity_desktop_cdp
  install_usage_monitor_runtime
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
