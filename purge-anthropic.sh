#!/usr/bin/env bash
# purge-anthropic.sh — Remove Anthropic / Claude products, configs, caches,
# credentials, and extensions on macOS (including macOS 26/27) and Linux.
#
# Compatible with bash 3.2+ (default macOS bash) and Linux bash.
#
# Usage:
#   ./purge-anthropic.sh [--dry-run] [--yes] [--clean-projects] [--clear-caches]

set -u

DRY_RUN=0
ASSUME_YES=0
CLEAN_PROJECTS=0
CLEAR_CACHES=0
FAILURES=0

export HOMEBREW_NO_AUTO_UPDATE=1
export HOMEBREW_NO_ENV_HINTS=1

usage() {
  cat <<'EOF'
Usage: purge-anthropic.sh [options]

Options:
  --dry-run          Print what would be removed without making changes
  --yes, -y          Skip the initial confirmation prompt
  --clean-projects   Also delete CLAUDE.md, CLAUDE.local.md, and .claude/ under $HOME (depth <= 4)
  --clear-caches     Also purge global npm, pip, and Homebrew caches
  -h, --help         Show this help message
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --dry-run)        DRY_RUN=1 ;;
    --yes|-y)         ASSUME_YES=1 ;;
    --clean-projects) CLEAN_PROJECTS=1 ;;
    --clear-caches)   CLEAR_CACHES=1 ;;
    -h|--help)        usage; exit 0 ;;
    *)
      echo "Unknown option: $1" >&2
      usage >&2
      exit 1
      ;;
  esac
  shift
done

OS="$(uname -s)"
case "$OS" in
  Darwin|Linux) ;;
  *)
    echo "Unsupported OS: $OS (expected Darwin or Linux)" >&2
    exit 1
    ;;
esac

XDG_CFG="${XDG_CONFIG_HOME:-$HOME/.config}"
XDG_CACHE="${XDG_CACHE_HOME:-$HOME/.cache}"
XDG_DATA="${XDG_DATA_HOME:-$HOME/.local/share}"
MISE_DATA="${MISE_DATA_DIR:-$XDG_DATA/mise}"

log()  { printf '[*] %s\n' "$*"; }
warn() { printf '[!] %s\n' "$*" >&2; }

run_cmd() {
  if [ "$DRY_RUN" -eq 1 ]; then
    printf '[dry-run] %s\n' "$*"
    return 0
  fi
  "$@"
  local rc=$?
  if [ "$rc" -ne 0 ]; then
    warn "Command failed (exit $rc): $*"
    FAILURES=$((FAILURES + 1))
  fi
  return "$rc"
}

run_cmd_best_effort() {
  if [ "$DRY_RUN" -eq 1 ]; then
    printf '[dry-run] %s\n' "$*"
    return 0
  fi
  "$@" >/dev/null 2>&1 || true
}

remove_path() {
  local p="$1"
  if [ -e "$p" ] || [ -L "$p" ]; then
    log "Removing $p"
    run_cmd rm -rf -- "$p"
  fi
}

remove_root_path() {
  local p="$1"
  if [ -e "$p" ] || [ -L "$p" ]; then
    log "Removing (sudo) $p"
    run_cmd sudo rm -rf -- "$p"
  fi
}

remove_path_maybe_sudo() {
  local p="$1"
  if [ -e "$p" ] || [ -L "$p" ]; then
    local parent
    parent="$(dirname "$p")"
    if [ -w "$p" ] && [ -w "$parent" ]; then
      remove_path "$p"
    else
      remove_root_path "$p"
    fi
  fi
}

# Safe replacement for unquoted glob expansion:
# finds direct children of <dir> matching case-insensitive <pattern> using NUL delimiters.
remove_matching_in_dir() {
  local dir="$1"
  local pattern="$2"
  local use_sudo="${3:-0}"
  local match
  [ -d "$dir" ] || return 0
  while IFS= read -r -d '' match; do
    if [ "$use_sudo" -eq 1 ]; then
      remove_root_path "$match"
    else
      remove_path "$match"
    fi
  done < <(find "$dir" -mindepth 1 -maxdepth 1 -iname "$pattern" -print0 2>/dev/null)
}

redact_line() {
  # Redact sk-ant-* tokens, KEY/TOKEN/SECRET=... assignments, and Fish `set ... *KEY*|*TOKEN*|*SECRET* <val>`
  sed -E \
    -e 's/sk-ant-[A-Za-z0-9_-]+/[REDACTED]/g' \
    -e 's/([Kk][Ee][Yy]|[Tt][Oo][Kk][Ee][Nn]|[Ss][Ee][Cc][Rr][Ee][Tt])[[:space:]]*=[[:space:]]*.*/\1=[REDACTED]/g' \
    -e 's/(set[[:space:]]+([^[:space:]]+[[:space:]]+)*[A-Za-z0-9_]*([Kk][Ee][Yy]|[Tt][Oo][Kk][Ee][Nn]|[Ss][Ee][Cc][Rr][Ee][Tt])[A-Za-z0-9_]*)[[:space:]]+.*/\1 [REDACTED]/g'
}

is_known_brew_pkg() {
  case "$1" in
    claude|claude-code|claude-code@*|anthropic)
      return 0
      ;;
    *)
      return 1
      ;;
  esac
}

is_known_linux_pkg() {
  case "$1" in
    claude-code|claude-code-bin|claude-desktop|claude-desktop-bin|anthropic-cli)
      return 0
      ;;
    *)
      return 1
      ;;
  esac
}

if [ "$DRY_RUN" -eq 0 ] && [ "$ASSUME_YES" -eq 0 ]; then
  echo "This will remove Anthropic / Claude apps, CLI tools, configs, caches, and credentials on this $OS machine."
  printf "Continue? [y/N] "
  read -r reply
  case "$reply" in
    y|Y|yes|YES) ;;
    *) echo "Aborted."; exit 0 ;;
  esac
fi

# 1. Stop running Claude/Anthropic processes safely (scoped to current UID, preserving ancestors)
log "Stopping running Claude/Anthropic processes..."
if [ "$OS" = "Darwin" ] && command -v osascript >/dev/null 2>&1; then
  if pgrep -u "$(id -u)" -x "Claude" >/dev/null 2>&1; then
    log "Requesting Claude.app to quit gracefully..."
    run_cmd_best_effort osascript -e 'tell application "Claude" to quit'
    [ "$DRY_RUN" -eq 0 ] && sleep 1
  fi
fi

if command -v pgrep >/dev/null 2>&1; then
  # Build full ancestor PID list so we never kill our own shell or terminal
  ANCESTORS=" $$ $PPID "
  cur_pid="$PPID"
  while [ -n "$cur_pid" ] && [ "$cur_pid" -gt 1 ] 2>/dev/null; do
    parent_pid="$(ps -p "$cur_pid" -o ppid= 2>/dev/null | tr -d ' ')"
    [ -z "$parent_pid" ] && break
    case "$ANCESTORS" in
      *" $parent_pid "*) break ;;
    esac
    ANCESTORS="${ANCESTORS}${parent_pid} "
    cur_pid="$parent_pid"
  done

  MY_UID="$(id -u)"
  TARGET_PIDS=""
  for pname in "Claude" "claude" "claude-code" "claude-desktop" "Claude Helper" "Claude Helper (Renderer)" "Claude Helper (GPU)" "Claude Helper (Plugin)"; do
    for pid in $(pgrep -u "$MY_UID" -x "$pname" 2>/dev/null || true); do
      case "$ANCESTORS" in
        *" $pid "*) continue ;;
      esac
      case " $TARGET_PIDS " in
        *" $pid "*) continue ;;
      esac
      TARGET_PIDS="$TARGET_PIDS $pid"
    done
  done
  for pid in $(pgrep -u "$MY_UID" -f '/Applications/Claude\.app/|@anthropic-ai/claude-code' 2>/dev/null || true); do
    case "$ANCESTORS" in
      *" $pid "*) continue ;;
    esac
    cmd="$(ps -p "$pid" -o command= 2>/dev/null || true)"
    case "$cmd" in
      *purge-anthropic*) continue ;;
    esac
    case " $TARGET_PIDS " in
      *" $pid "*) continue ;;
    esac
    TARGET_PIDS="$TARGET_PIDS $pid"
  done

  if [ -n "$TARGET_PIDS" ]; then
    for pid in $TARGET_PIDS; do
      kill -0 "$pid" 2>/dev/null || continue
      cmd="$(ps -p "$pid" -o command= 2>/dev/null || true)"
      log "Sending SIGTERM to PID $pid ($cmd)"
      run_cmd_best_effort kill -TERM "$pid"
    done
    if [ "$DRY_RUN" -eq 0 ]; then
      sleep 2
      for pid in $TARGET_PIDS; do
        if kill -0 "$pid" 2>/dev/null; then
          log "Escalating to SIGKILL for PID $pid"
          run_cmd_best_effort kill -KILL "$pid"
        fi
      done
    fi
  fi
fi

# 2. Uninstall Claude Code CLI across package managers
log "Uninstalling Claude Code CLI packages..."
if command -v npm >/dev/null 2>&1; then
  if npm list -g --depth=0 @anthropic-ai/claude-code >/dev/null 2>&1; then
    run_cmd npm uninstall -g @anthropic-ai/claude-code
  fi
fi
if command -v pnpm >/dev/null 2>&1; then
  if pnpm list -g --depth=0 2>/dev/null | grep -q '@anthropic-ai/claude-code'; then
    run_cmd pnpm remove -g @anthropic-ai/claude-code
  fi
fi
if command -v yarn >/dev/null 2>&1; then
  if yarn global list 2>/dev/null | grep -q '@anthropic-ai/claude-code'; then
    run_cmd yarn global remove @anthropic-ai/claude-code
  fi
fi
if command -v bun >/dev/null 2>&1; then
  if bun pm ls -g 2>/dev/null | grep -q '@anthropic-ai/claude-code'; then
    run_cmd bun remove -g @anthropic-ai/claude-code
  fi
fi

# Check multi-version Node managers (nvm, fnm, volta, asdf) for leftover @anthropic-ai/claude-code and bin/claude shims
for node_mgr_dir in \
  "$HOME/.nvm/versions/node" \
  "$HOME/.local/share/fnm/node-versions" \
  "$HOME/.fnm/node-versions" \
  "$HOME/.volta/tools/image/packages" \
  "$HOME/.asdf/installs/nodejs"
do
  if [ -d "$node_mgr_dir" ]; then
    while IFS= read -r -d '' nm_hit; do
      remove_path "$nm_hit"
    done < <(find "$node_mgr_dir" -maxdepth 6 -type d -path '*/@anthropic-ai/claude-code' -print0 2>/dev/null)
    while IFS= read -r -d '' bin_hit; do
      link_target="$(readlink "$bin_hit" 2>/dev/null || true)"
      case "$link_target" in
        *@anthropic-ai/claude-code*)
          remove_path "$bin_hit"
          ;;
        *)
          # Also remove if it became a broken symlink after package deletion
          if [ -L "$bin_hit" ] && [ ! -e "$bin_hit" ]; then
            remove_path "$bin_hit"
          fi
          ;;
      esac
    done < <(find "$node_mgr_dir" -maxdepth 4 -type l -path '*/bin/claude' -print0 2>/dev/null)
  fi
done
remove_path "$HOME/.volta/bin/claude"
remove_path "$HOME/.asdf/shims/claude"

# Homebrew (macOS & Linuxbrew): detect brew even if not in PATH
BREW_BIN=""
if command -v brew >/dev/null 2>&1; then
  BREW_BIN="$(command -v brew)"
else
  for candidate in /opt/homebrew/bin/brew /usr/local/bin/brew /home/linuxbrew/.linuxbrew/bin/brew; do
    if [ -x "$candidate" ]; then
      BREW_BIN="$candidate"
      break
    fi
  done
fi

if [ -n "$BREW_BIN" ]; then
  log "Removing Homebrew formulas, casks, and cached downloads for Claude/Anthropic..."
  for cask in $("$BREW_BIN" list --cask 2>/dev/null | grep -iE 'claude|anthropic' || true); do
    if is_known_brew_pkg "$cask"; then
      log "Uninstalling Homebrew cask: $cask"
      if [ "$DRY_RUN" -eq 1 ]; then
        printf '[dry-run] %s uninstall --cask --zap %s\n' "$BREW_BIN" "$cask"
      elif ! "$BREW_BIN" uninstall --cask --zap "$cask" 2>/dev/null; then
        run_cmd "$BREW_BIN" uninstall --cask "$cask" || true
      fi
    else
      warn "Skipping unrecognized Homebrew cask matching claude/anthropic (remove manually if desired): $cask"
    fi
  done
  for formula in $("$BREW_BIN" list --formula 2>/dev/null | grep -iE 'claude|anthropic' || true); do
    if is_known_brew_pkg "$formula"; then
      log "Uninstalling Homebrew formula: $formula"
      run_cmd "$BREW_BIN" uninstall --force "$formula" || true
    else
      warn "Skipping unrecognized Homebrew formula matching claude/anthropic (remove manually if desired): $formula"
    fi
  done
  for tap in $("$BREW_BIN" tap 2>/dev/null | grep -iE 'claude|anthropic' || true); do
    case "$tap" in
      anthropics/*|anthropic/*)
        log "Untapping Homebrew tap: $tap"
        run_cmd "$BREW_BIN" untap "$tap" || true
        ;;
      *)
        warn "Skipping unrecognized Homebrew tap matching claude/anthropic (untap manually if desired): $tap"
        ;;
    esac
  done
  BREW_CACHE="$("$BREW_BIN" --cache 2>/dev/null || true)"
  if [ -n "$BREW_CACHE" ] && [ -d "$BREW_CACHE" ]; then
    while IFS= read -r -d '' cached; do
      remove_path "$cached"
    done < <(find "$BREW_CACHE" -maxdepth 3 \( -iname '*claude*' -o -iname '*anthropic*' \) -print0 2>/dev/null)
  fi
fi

# mise & npx (used by Omarchy lazy-loaded stubs and mise-managed tools)
if command -v mise >/dev/null 2>&1; then
  log "Checking mise for Claude/Anthropic tools..."
  for mise_tool in $(mise ls --installed 2>/dev/null | awk '{print $1}' | grep -iE 'claude|anthropic' | sort -u || true); do
    log "Uninstalling mise tool: $mise_tool"
    run_cmd mise uninstall "$mise_tool" || true
  done
fi
remove_matching_in_dir "$MISE_DATA/shims" "*claude*"
remove_matching_in_dir "$MISE_DATA/shims" "*anthropic*"
remove_matching_in_dir "$MISE_DATA/installs" "*claude*"
remove_matching_in_dir "$MISE_DATA/installs" "*anthropic*"

if [ -d "$HOME/.npm/_npx" ]; then
  log "Cleaning Claude/Anthropic entries from npx cache..."
  for npx_dir in "$HOME/.npm/_npx"/*; do
    [ -d "$npx_dir" ] || continue
    if [ -d "$npx_dir/node_modules/@anthropic-ai" ] || \
       grep -qiE '@anthropic-ai|claude-code' "$npx_dir/package.json" 2>/dev/null; then
      remove_path "$npx_dir"
    fi
  done
fi

# Native installer & CLI leftovers (including custom XDG and CLAUDE_CONFIG_DIR)
log "Removing Claude Code binaries, configs, and caches..."
SEEN_PATHS="|"
for p in \
  "$HOME/.local/bin/claude" \
  "$XDG_DATA/claude" \
  "$HOME/.local/share/claude" \
  "$HOME/.claude" \
  "$HOME/.claude.json" \
  "$XDG_CACHE/claude" \
  "$XDG_CACHE/claude-cli-nodejs" \
  "$HOME/.cache/claude" \
  "$HOME/.cache/claude-cli-nodejs" \
  "$XDG_CFG/claude" \
  "$XDG_CFG/claude-code" \
  "$HOME/.config/claude" \
  "$HOME/.config/claude-code"
do
  case "$SEEN_PATHS" in
    *"|$p|"*) continue ;;
  esac
  SEEN_PATHS="${SEEN_PATHS}${p}|"
  remove_path "$p"
done
remove_matching_in_dir "$HOME" ".claude.json.backup*"

if [ -n "${CLAUDE_CONFIG_DIR:-}" ] && [ "$CLAUDE_CONFIG_DIR" != "/" ] && [ "$CLAUDE_CONFIG_DIR" != "$HOME" ]; then
  remove_path "$CLAUDE_CONFIG_DIR"
fi

# 3. OS-specific desktop app, system files, services, and credentials
if [ "$OS" = "Darwin" ]; then
  log "Cleaning macOS Claude Desktop app, Library data, and LaunchAgents..."
  remove_path_maybe_sudo "/Applications/Claude.app"
  remove_path "$HOME/Applications/Claude.app"
  remove_path "$HOME/Library/Application Support/Claude"
  remove_path "$HOME/Library/Caches/Claude"
  remove_path "$HOME/Library/Caches/claude-cli-nodejs"
  remove_path "$HOME/Library/Logs/Claude"

  remove_matching_in_dir "$HOME/Library/Caches" "com.anthropic.*"
  remove_matching_in_dir "$HOME/Library/Preferences" "com.anthropic.*.plist"
  remove_matching_in_dir "$HOME/Library/Saved Application State" "com.anthropic.*"
  remove_matching_in_dir "$HOME/Library/HTTPStorages" "com.anthropic.*"
  remove_matching_in_dir "$HOME/Library/WebKit" "com.anthropic.*"
  remove_matching_in_dir "$HOME/Library/Cookies" "com.anthropic.*"
  remove_matching_in_dir "$HOME/Library/Containers" "*anthropic*"
  remove_matching_in_dir "$HOME/Library/Group Containers" "*anthropic*"

  # Unload user LaunchAgents before removing
  if [ -d "$HOME/Library/LaunchAgents" ]; then
    while IFS= read -r -d '' plist; do
      log "Unloading user LaunchAgent: $plist"
      run_cmd_best_effort launchctl bootout "gui/$(id -u)" "$plist"
      remove_path "$plist"
    done < <(find "$HOME/Library/LaunchAgents" -mindepth 1 -maxdepth 1 \( -iname '*anthropic*' -o -iname '*claude*' \) -print0 2>/dev/null)
  fi

  # Unload system LaunchAgents / LaunchDaemons before removing
  for sys_dir in /Library/LaunchAgents /Library/LaunchDaemons; do
    if [ -d "$sys_dir" ]; then
      while IFS= read -r -d '' plist; do
        log "Unloading system service: $plist"
        run_cmd_best_effort sudo launchctl bootout system "$plist"
        remove_root_path "$plist"
      done < <(find "$sys_dir" -mindepth 1 -maxdepth 1 \( -iname '*anthropic*' -o -iname '*claude*' \) -print0 2>/dev/null)
    fi
  done

  # Flush cached macOS preferences
  run_cmd_best_effort killall cfprefsd

  # Remove Keychain entries (avoiding interactive prompts during --dry-run)
  if [ "$DRY_RUN" -eq 1 ]; then
    printf '[dry-run] Would delete macOS Keychain entries matching "Claude Code-credentials*" and "Claude Safe Storage"\n'
  else
    log "Removing macOS Keychain credentials..."
    KEYCHAIN_SERVICES="Claude Code-credentials
Claude Safe Storage"
    # Also discover hashed Claude Code-credentials-<hash> service names from metadata
    extra_svcs="$(security dump-keychain 2>/dev/null | grep -oE '"Claude Code-credentials-[^"]+"' | tr -d '"' | sort -u || true)"
    if [ -n "$extra_svcs" ]; then
      KEYCHAIN_SERVICES="${KEYCHAIN_SERVICES}
${extra_svcs}"
    fi
    printf '%s\n' "$KEYCHAIN_SERVICES" | while IFS= read -r svc; do
      [ -n "$svc" ] || continue
      while security find-generic-password -s "$svc" >/dev/null 2>&1; do
        log "Deleting Keychain entry: $svc"
        if ! security delete-generic-password -s "$svc" >/dev/null 2>&1; then
          warn "Could not delete Keychain entry '$svc' (keychain may be locked)"
          break
        fi
      done
    done
  fi
else
  log "Cleaning Linux packages, desktop data, and systemd units..."
  if command -v dpkg-query >/dev/null 2>&1; then
    for deb_pkg in $(dpkg-query -W -f='${Package}\n' 2>/dev/null | grep -iE 'claude|anthropic' || true); do
      if is_known_linux_pkg "$deb_pkg"; then
        log "Purging Debian/Ubuntu package: $deb_pkg"
        run_cmd sudo apt purge -y "$deb_pkg"
      else
        warn "Skipping unrecognized Debian/Ubuntu package matching claude/anthropic (remove manually if desired): $deb_pkg"
      fi
    done
  fi
  if command -v rpm >/dev/null 2>&1 && command -v dnf >/dev/null 2>&1; then
    for rpm_pkg in $(rpm -qa --qf '%{NAME}\n' 2>/dev/null | grep -iE 'claude|anthropic' || true); do
      if is_known_linux_pkg "$rpm_pkg"; then
        log "Removing Fedora/RHEL package: $rpm_pkg"
        run_cmd sudo dnf remove -y "$rpm_pkg"
      else
        warn "Skipping unrecognized Fedora/RHEL package matching claude/anthropic (remove manually if desired): $rpm_pkg"
      fi
    done
  fi
  if command -v pacman >/dev/null 2>&1; then
    for arch_pkg in $(pacman -Qq 2>/dev/null | grep -iE 'claude|anthropic' || true); do
      if is_known_linux_pkg "$arch_pkg"; then
        log "Removing Arch/AUR package: $arch_pkg"
        run_cmd sudo pacman -Rs --noconfirm "$arch_pkg"
      else
        warn "Skipping unrecognized Arch/AUR package matching claude/anthropic (remove manually if desired): $arch_pkg"
      fi
    done
  fi
  if command -v flatpak >/dev/null 2>&1; then
    for fp_app in $(flatpak list --app --columns=application 2>/dev/null | grep -iE 'claude|anthropic' || true); do
      case "$fp_app" in
        com.anthropic.Claude|com.anthropic.claude)
          log "Uninstalling Flatpak app: $fp_app"
          run_cmd flatpak uninstall -y --delete-data "$fp_app"
          ;;
        *)
          warn "Skipping unrecognized Flatpak app matching claude/anthropic (remove manually if desired): $fp_app"
          ;;
      esac
    done
  fi
  if command -v snap >/dev/null 2>&1; then
    for snap_pkg in $(snap list 2>/dev/null | awk 'NR>1 {print $1}' | grep -iE 'claude|anthropic' || true); do
      if is_known_linux_pkg "$snap_pkg"; then
        log "Removing Snap package: $snap_pkg"
        run_cmd sudo snap remove --purge "$snap_pkg"
      else
        warn "Skipping unrecognized Snap package matching claude/anthropic (remove manually if desired): $snap_pkg"
      fi
    done
  fi

  for p in \
    "$XDG_CFG/Claude" \
    "$XDG_CACHE/Claude" \
    "$XDG_DATA/Claude" \
    "$HOME/.config/Claude" \
    "$HOME/.cache/Claude" \
    "$HOME/.local/share/Claude"
  do
    remove_path "$p"
  done

  remove_matching_in_dir "$XDG_DATA/applications" "*claude*.desktop"
  remove_matching_in_dir "$HOME/.local/share/applications" "*claude*.desktop"

  # Disable & stop systemd user units before deleting them
  if [ -d "$XDG_CFG/systemd/user" ]; then
    while IFS= read -r -d '' unit; do
      unit_name="$(basename "$unit")"
      if command -v systemctl >/dev/null 2>&1; then
        log "Disabling systemd user unit: $unit_name"
        run_cmd_best_effort systemctl --user disable --now "$unit_name"
      fi
      remove_path "$unit"
    done < <(find "$XDG_CFG/systemd/user" -mindepth 1 -maxdepth 1 \( -iname '*claude*' -o -iname '*anthropic*' \) -print0 2>/dev/null)
    if command -v systemctl >/dev/null 2>&1; then
      run_cmd_best_effort systemctl --user daemon-reload
    fi
  fi

  if command -v secret-tool >/dev/null 2>&1; then
    log "Clearing libsecret / GNOME Keyring entries..."
    run_cmd_best_effort secret-tool clear service "Claude Code-credentials"
    run_cmd_best_effort secret-tool clear service "Claude Safe Storage"
    run_cmd_best_effort secret-tool clear application "Claude"
  fi
fi

# 4. IDE extensions
log "Removing IDE extensions..."
for editor in code cursor windsurf codium code-insiders; do
  if command -v "$editor" >/dev/null 2>&1; then
    for ext in $("$editor" --list-extensions 2>/dev/null | grep -i '^anthropic\.' || true); do
      log "Uninstalling $editor extension: $ext"
      run_cmd "$editor" --uninstall-extension "$ext" || true
    done
  fi
done

for extdir in \
  "$HOME/.vscode/extensions" \
  "$HOME/.vscode-insiders/extensions" \
  "$HOME/.vscode-server/extensions" \
  "$HOME/.cursor/extensions" \
  "$HOME/.windsurf/extensions" \
  "$HOME/.vscode-oss/extensions"
do
  remove_matching_in_dir "$extdir" "anthropic.*"
done

# 5. Python SDKs & optional package manager caches
log "Removing Python Anthropic SDKs..."
SEEN_PIPS=" "
for py_pip in pip3 pip; do
  if command -v "$py_pip" >/dev/null 2>&1; then
    pip_real="$(command -v "$py_pip")"
    case "$SEEN_PIPS" in
      *" $pip_real "*) continue ;;
    esac
    SEEN_PIPS="${SEEN_PIPS}${pip_real} "
    for pkg in anthropic claude-agent-sdk claude-code-sdk; do
      if "$py_pip" show "$pkg" >/dev/null 2>&1; then
        if [ "$DRY_RUN" -eq 1 ]; then
          printf '[dry-run] %s uninstall -y %s\n' "$py_pip" "$pkg"
        else
          pip_err="$("$py_pip" uninstall -y "$pkg" 2>&1)"
          pip_rc=$?
          if [ "$pip_rc" -ne 0 ]; then
            case "$pip_err" in
              *externally-managed-environment*)
                warn "$py_pip cannot uninstall '$pkg' (PEP 668 externally-managed environment). Remove via your OS package manager or venv."
                ;;
              *)
                warn "Failed to uninstall Python package '$pkg' via $py_pip: $pip_err"
                FAILURES=$((FAILURES + 1))
                ;;
            esac
          fi
        fi
      fi
    done
  fi
done

if command -v pipx >/dev/null 2>&1 && pipx list 2>/dev/null | grep -qi 'claude-code'; then
  run_cmd pipx uninstall claude-code || true
fi
if command -v uv >/dev/null 2>&1; then
  for uv_pkg in claude-code anthropic; do
    if uv tool list 2>/dev/null | grep -qi "^${uv_pkg}[[:space:]]"; then
      run_cmd uv tool uninstall "$uv_pkg" || true
    fi
  done
fi

if [ "$CLEAR_CACHES" -eq 1 ]; then
  log "Purging npm, pip, and Homebrew caches..."
  command -v npm >/dev/null 2>&1 && run_cmd npm cache clean --force || true
  command -v pip3 >/dev/null 2>&1 && run_cmd pip3 cache purge || true
  [ -n "$BREW_BIN" ] && run_cmd "$BREW_BIN" cleanup --prune=all || true
fi

# 6. Project-level files (CLAUDE.md, CLAUDE.local.md, and .claude/)
# Uses -xdev and prunes cloud-storage / VCS / Trash dirs; NUL-delimited to prevent newline injection.
log "Scanning for project-level CLAUDE.md, CLAUDE.local.md, and .claude/ (depth <= 4, same filesystem)..."
project_found=0
while IFS= read -r -d '' hit; do
  project_found=1
  if [ "$CLEAN_PROJECTS" -eq 1 ]; then
    remove_path "$hit"
  else
    printf '    %s\n' "$hit"
  fi
done < <(find "$HOME" -xdev -maxdepth 4 \
  \( -path "$HOME/.claude" \
     -o -path "$HOME/Library" \
     -o -path "$HOME/.vscode" \
     -o -path "$HOME/.vscode-insiders" \
     -o -path "$HOME/.vscode-server" \
     -o -path "$HOME/.cursor" \
     -o -path "$HOME/.windsurf" \
     -o -path "$HOME/.antigravity" \
     -o -path "$HOME/Dropbox" \
     -o -path "$HOME/OneDrive" \
     -o -path "$HOME/Google Drive" \
     -o -path "$HOME/iCloud Drive" \
     -o -name ".Trash" \
     -o -name ".git" \
     -o -name "node_modules" \) -prune \
  -o \( -iname "CLAUDE.md" -o -iname "CLAUDE.local.md" -o -name ".claude" \) -print0 2>/dev/null)

if [ "$project_found" -eq 1 ] && [ "$CLEAN_PROJECTS" -eq 0 ]; then
  warn "Project-level files listed above were NOT deleted (re-run with --clean-projects to delete them)."
fi

# 7. Shell profile, mise config, & Omarchy default-agent check (report only, secrets redacted)
log "Checking shell profiles and mise/Omarchy configs for ANTHROPIC/CLAUDE references..."
profile_hits="$(grep -rnI -iE 'anthropic|claude' \
  "$HOME/.zshrc" "$HOME/.zprofile" "$HOME/.zshenv" \
  "$HOME/.bashrc" "$HOME/.bash_profile" "$HOME/.profile" \
  "$XDG_CFG/fish/config.fish" \
  "$XDG_CFG/mise/config.toml" "/etc/mise/config.toml" 2>/dev/null | redact_line || true)"
if [ -n "$profile_hits" ]; then
  warn "Manual edit recommended — found references in shell/mise configs (values redacted):"
  printf '%s\n' "$profile_hits" | sed 's/^/    /'
fi

if [ -d "$XDG_CFG/omarchy" ] || command -v omarchy >/dev/null 2>&1; then
  omarchy_hits="$(grep -rnI -iE 'anthropic|claude' "$XDG_CFG/omarchy" 2>/dev/null | redact_line || true)"
  if [ -n "$omarchy_hits" ]; then
    warn "Omarchy config references Claude (switch default agent via 'omarchy default agent <other>' or Setup -> Defaults -> Agent):"
    printf '%s\n' "$omarchy_hits" | sed 's/^/    /'
  fi
fi

# 8. Final verification sweep (pruning TCC-protected macOS Library dirs to avoid permission popups)
log "Running final sweep for any remaining claude/anthropic files..."
remaining=""
if [ "$OS" = "Darwin" ]; then
  remaining="$(find "$HOME/Library" /Applications /usr/local /opt -maxdepth 3 \
    \( -path "$HOME/Library/Mail" \
       -o -path "$HOME/Library/Messages" \
       -o -path "$HOME/Library/Safari" \
       -o -path "$HOME/Library/Calendars" \
       -o -path "$HOME/Library/Contacts" \
       -o -path "$HOME/Library/Photos" \
       -o -path "$HOME/Library/Reminders" \
       -o -path "$HOME/Library/Notes" \
       -o -path "$HOME/Library/CloudStorage" \
       -o -path "$HOME/Library/Accounts" \
       -o -path "$HOME/Library/HomeKit" \
       -o -path "$HOME/Library/Suggestions" \
       -o -path "$HOME/Library/PersonalizationPortrait" \
       -o -path "$HOME/Library/Biome" \
       -o -path "$HOME/Library/Metadata" \
       -o -path "$HOME/Library/IdentityServices" \) -prune \
    -o \( -iname '*claude*' -o -iname '*anthropic*' \) -print 2>/dev/null || true)"
else
  remaining="$(find "$XDG_CFG" "$XDG_CACHE" "$XDG_DATA" /usr/local /opt -maxdepth 3 \
    \( -iname '*claude*' -o -iname '*anthropic*' \) -print 2>/dev/null || true)"
fi

if [ -n "$remaining" ]; then
  warn "Remaining matches found (review before deleting):"
  printf '%s\n' "$remaining" | sed 's/^/    /'
else
  log "Sweep complete — no remaining system/app matches found."
fi

if [ "$FAILURES" -gt 0 ]; then
  warn "Finished with $FAILURES error(s) — review warnings above."
  exit 1
fi

log "Done. Remember to remove any browser extensions/site data and revoke API keys at console.anthropic.com if desired."
