# purge-anthropic

A cross-platform shell script to completely remove Anthropic and Claude products—including Claude Code, Claude Desktop, SDKs, IDE extensions, caches, configs, and stored credentials—from **macOS** (including macOS 26/27) and **Linux** machines.

Written for POSIX/bash 3.2+ compatibility so it runs out of the box with macOS's default `/bin/bash` as well as standard Linux bash.

---

## Usage

Make sure the script is executable:

```bash
chmod +x ./purge-anthropic.sh
```

Preview what will be removed without making any changes:

```bash
./purge-anthropic.sh --dry-run
```

Run interactively (prompts for confirmation before deleting):

```bash
./purge-anthropic.sh
```

Run a full, non-interactive cleanup including project-level files (`CLAUDE.md`, `.claude/`) and package manager caches:

```bash
./purge-anthropic.sh --yes --clean-projects --clear-caches
```

### Options

| Flag | Description |
| --- | --- |
| `--dry-run` | Print every action and path that would be removed without making changes. |
| `--yes`, `-y` | Skip the initial confirmation prompt. |
| `--clean-projects` | Also delete `CLAUDE.md`, `CLAUDE.local.md`, and `.claude/` directories found under `$HOME` (up to depth 4, same filesystem, skipping cloud drives). Without this flag, they are only listed. **Caution:** This option will remove skills, commands, hooks and settings inside the `.claude` folder of your projects. Back them up first if you want them. (`.mcp.json` is not auto-deleted because it is shared across non-Anthropic tools.) |
| `--clear-caches` | Also purge global `npm`, `pip`, and Homebrew caches. |
| `-h`, `--help` | Display usage information and exit. |

---

## What It Does

1. **Stops running processes**
   Gracefully quits `Claude.app` on macOS, then terminates matching `claude`/`anthropic` processes scoped to your UID while preserving your ancestor shell/terminal chain (escalating to `SIGKILL` if needed).

2. **Uninstalls Claude Code (CLI), Homebrew, & `mise`/`npx` installs**
   - Uninstalls `@anthropic-ai/claude-code` via `npm`, `pnpm`, `yarn`, and `bun` if installed, and cleans `@anthropic-ai/claude-code` packages and dangling `bin/claude` symlinks/shims across multi-version Node managers (`nvm`, `fnm`, `volta`, `asdf`).
   - **Homebrew (macOS & Linuxbrew)**: automatically locates `brew` (with `HOMEBREW_NO_AUTO_UPDATE=1`), uninstalls known `claude` / `claude-code` / `anthropic` casks (using `--zap` with fallback) and formulas, untaps `anthropics/*`/`anthropic/*` taps, warns on any unrecognized substring matches, and deletes matching files from the Homebrew download cache.
   - **Omarchy / `mise` / `npx`**: uninstalls any `claude`/`anthropic` tools managed by `mise`, removes matching `mise` shims/installs (honoring `$MISE_DATA_DIR`), and deletes `@anthropic-ai`/`claude-code` entries from `~/.npm/_npx` (without wiping unrelated `npx` caches).
   - Removes native installer binaries, configs, timestamped backups, and caches (honoring `$XDG_CONFIG_HOME`, `$XDG_CACHE_HOME`, `$XDG_DATA_HOME`, and `$CLAUDE_CONFIG_DIR`):
     - `~/.local/bin/claude`, `~/.local/share/claude`
     - `~/.claude`, `~/.claude.json`, `~/.claude.json.backup*`
     - `~/.cache/claude`, `~/.cache/claude-cli-nodejs`
     - `~/.config/claude`, `~/.config/claude-code`

3. **Removes Claude Desktop & OS-specific files**
   - **macOS**:
     - Removes `/Applications/Claude.app` (falling back to `sudo` if not user-writable) and `~/Applications/Claude.app`.
     - Cleans `~/Library` entries (`Application Support`, `Caches`, `Logs`, `Preferences`, `Saved Application State`, `HTTPStorages`, `WebKit`, `Cookies`, `Containers`, and `Group Containers` matching `com.anthropic.*` / `*anthropic*`).
     - Unloads (`launchctl bootout`) and removes user and system `LaunchAgents` / `LaunchDaemons` matching `*anthropic*` or `*claude*`.
     - Flushes `cfprefsd` so cached preference plists are cleared.
     - Deletes `Claude Code-credentials` (including hashed `Claude Code-credentials-*` entries) and `Claude Safe Storage` from the macOS Keychain.
   - **Linux (including Arch / Omarchy)**:
     - Removes known Anthropic/Claude packages (`claude-code`, `claude-code-bin`, `claude-desktop`, `claude-desktop-bin`, `anthropic-cli`) via `apt`, `dnf`, `pacman -Rs`, `flatpak`, or `snap`, and warns on any other unrecognized substring matches for manual review.
     - Deletes `~/.config/Claude`, `~/.cache/Claude`, `~/.local/share/Claude` (and XDG equivalents) and `.desktop` launchers.
     - Disables and stops (`systemctl --user disable --now`) matching user `systemd` units before deleting them and reloading `systemd --user`.
     - Clears `Claude Code-credentials`, `Claude Safe Storage`, and `Claude` entries from `libsecret` / GNOME Keyring via `secret-tool`.

4. **Removes IDE extensions**
   - Uninstalls `anthropic.*` extensions from `code`, `cursor`, `windsurf`, `codium`, and `code-insiders` if installed, and cleans matching directories under `~/.vscode/extensions`, `~/.vscode-insiders/extensions`, `~/.vscode-server/extensions`, `~/.cursor/extensions`, `~/.windsurf/extensions`, and `~/.vscode-oss/extensions`.

5. **Removes Python SDKs & optional caches**
   - Uninstalls `anthropic`, `claude-agent-sdk`, and `claude-code-sdk` via `pip3`/`pip` (detecting PEP 668 externally-managed environments), `claude-code` via `pipx`, and `claude-code`/`anthropic` via `uv tool`.
   - When `--clear-caches` is set, runs `npm cache clean --force`, `pip3 cache purge`, and `brew cleanup --prune=all`.

6. **Scans project files, shell profiles, `mise`, & Omarchy configs**
   - Scans `$HOME` (depth ≤ 4, same filesystem, pruning cloud storage drives like `Library/CloudStorage`, `Dropbox`, `OneDrive`, `Google Drive`, `.Trash`, `.git`, and `node_modules`) for `CLAUDE.md`, `CLAUDE.local.md`, and `.claude/` (reports them by default, or deletes them with `--clean-projects`).
   - Searches shell profiles (`~/.zshrc`, `~/.bashrc`, etc.) and `mise` configs (`~/.config/mise/config.toml`, `/etc/mise/config.toml`) for `anthropic` or `claude` references and reports matching lines with API keys/tokens redacted.
   - On Omarchy systems, scans `~/.config/omarchy` (skipping binary files) and warns if Claude is still configured as the default agent.

7. **Runs a final verification sweep**
   - Searches standard application and library directories (pruning macOS TCC-protected directories like Mail/Messages/Safari/CloudStorage to avoid permission popups) for any remaining `*claude*` or `*anthropic*` paths and reports them for manual review. Exits non-zero if any removal failed.

---

## Manual Follow-Up Steps

A few items are intentionally left for manual cleanup:

- **Shell profiles & `mise` / Omarchy configs**: Remove any `ANTHROPIC_API_KEY` or `CLAUDE_*` exports reported by the script, then restart your shell. On Omarchy, switch your default agent via `omarchy default agent <other>` or *Setup → Defaults → Agent*.
- **JetBrains IDEs**: Uninstall any Claude/Anthropic plugins under *Settings → Plugins → Installed*.
- **Browsers**: Remove any Claude browser extensions and clear cookies/site data for `claude.ai`, `anthropic.com`, and `console.anthropic.com`.
- **Keychain / Keyring audit**: If you want to double-check, search **Keychain Access** (macOS) or **Seahorse / KWalletManager** (Linux) for `claude` and `anthropic`.
- **Account-side cleanup**: Revoke active API keys and sessions in `console.anthropic.com` and `claude.ai`.
