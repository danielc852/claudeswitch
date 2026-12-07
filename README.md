# ClaudeSwitch

A tiny macOS menu bar app for switching between several [Claude Code](https://claude.com/claude-code) accounts without logging out and in.

Each account lives in its own config folder (`CLAUDE_CONFIG_DIR`), so each one keeps its own login. ClaudeSwitch just records which one is active; the `claude` shell wrapper reads that and starts Claude Code with the right folder.

## How it works

| Account name | Config folder |
|---|---|
| `main` | `~/.claude` (the default) |
| anything else, e.g. `work` | `~/.claude_work` |

The active name is stored in `~/.claude_active`. The menu bar app and the `cs` command both read and write that file, so they always agree.

Switching only affects **new** `claude` sessions; running ones keep their account.

## Install

Requires macOS and the Xcode command line tools (`xcode-select --install`).

```sh
git clone https://github.com/danielc852/claudeswitch.git
cd claudeswitch
./build.sh                         # builds ~/Applications/ClaudeSwitch.app and launches it
echo "source $PWD/cs.zsh" >> ~/.zshrc && source ~/.zshrc
```

To start it at login: **System Settings → General → Login Items → + → ClaudeSwitch.app**.

### Add an account

Create a folder named `~/.claude_<name>`, then log it in once:

```sh
mkdir ~/.claude_work
cs work && claude      # then type /login
```

The menu and `cs` pick up new folders automatically; no rebuild needed. To remove an account, delete (or rename) its folder.

## Use

- **Menu bar:** click ✳︎, or press **⌃⌥C** anywhere, then press `1` / `2` / `3`.
- **Terminal:** `cs` shows the active account; `cs work` switches.
- Check which account a session uses with `/status` inside Claude Code, or `claude auth status`.

If the app was quit, reopen it from Spotlight (⌘Space → ClaudeSwitch) or just run `cs`.

## Notes

- Each config folder has its own settings, plugins, skills, MCP servers and history; they are not shared automatically.
- Logins are stored in the macOS Keychain per folder path. Renaming a folder means logging that account in again.
