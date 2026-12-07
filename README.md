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

### Usage table

The menu shows each account's plan usage, the same numbers as `/usage` in Claude Code:

```
✳︎ side 95%
     Account  5h          Week        🎟
     main     18% 2h40m   17% 1d10h   n/a
     work   100% 10m    17% 6d2h    n/a
  ✓  side   95% 23m     16% 5d1h    n/a
```

**🎟** is the account's limit resets (the free "Reset for free" grants on claude.ai): `1 (5d2h)` means one reset that expires in 5d2h, shown in green, and the menu bar title gets a 🎟. `used 5h ✓ 2h ago` (blue) means a reset was used on that account in the last day: its 5h, Week or Fable usage fell by 10 points or more while that limit's scheduled reset was still ahead. A drop at the scheduled time is the normal reset and isn't counted. The app only notices this while it is running. `0` means none. `n/a` means the server won't say from here (reason `surface`); check claude.ai → Settings → Usage instead. ClaudeSwitch only reads this. To use a reset, go to claude.ai, because Claude Code can't use one.

Each 5h/Week cell is the % used and the time until that quota resets. A cell turns orange from 70% and red from 90%. `0` switches to the account with the most room left, and `r` refreshes now. Usage also refreshes every 5 minutes, when the menu opens, and right after a quota resets.

The app reads each account's login from the Keychain with `/usr/bin/security`, so no prompt appears, and calls `https://api.anthropic.com/api/oauth/usage`. That address is not a documented API and may change. The app never renews a login, so an account you haven't used for a few hours shows "login stale" until you start `claude` on it.

If the app was quit, reopen it from Spotlight (⌘Space → ClaudeSwitch) or just run `cs`.

## Notes

- Each config folder has its own settings, plugins, skills, MCP servers and history; they are not shared automatically.
- Logins are stored in the macOS Keychain per folder path. Renaming a folder means logging that account in again.
