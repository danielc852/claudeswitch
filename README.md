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
     main     18% 2h40m   17% 1d10h   4
     work     100% 10m    17% 6d2h    3
  ✓  side     95% 23m     16% 5d1h    2
     codex    —           33% 2d23h   – · 3h20m ago
```

The `codex` row is [Codex](https://github.com/openai/codex)'s plan usage. Codex writes its rate-limit status into each session log, so the app reads the newest log in `~/.codex/sessions` (or `$CODEX_HOME/sessions`). That needs no login or network request, but the numbers are only as fresh as your last Codex session. `· 3h20m ago` appears once they're over an hour old, and a window whose reset has passed since then shows 0%. The row only appears if Codex is installed. It can't be switched to and is never picked as the freest.

**🎟** is how many limit resets (the free "Reset for free" tickets on claude.ai) each account has left. The server doesn't show these to Claude Code, so you keep the counts in `~/.claude_tickets`, one `<account> <count>` per line:

```
work 3
side 2
main 4
```

The app takes one off whenever it sees a ticket used: 5h, Week or Fable usage falls by 10 points or more before that limit's scheduled reset. It only notices while it's running, so fix the file by hand if a count drifts. If the server ever reports a count, that count is used instead. Using a ticket happens on claude.ai, because Claude Code can't.

Each 5h/Week cell is the % used and the time until that quota resets. A cell turns orange from 70% and red from 90%. `0` switches to the account with the most room left, and `r` refreshes now. Usage also refreshes every hour (including when you open the menu, if the last check is over an hour old) and right after a quota resets. If the server answers HTTP 429 (too many requests), the row keeps its last numbers marked `· stale` and the app waits before asking that account again: 1 hour, then doubling up to 4 hours. `r` skips the wait.

The app reads each account's login from the Keychain with `/usr/bin/security`, so no prompt appears, and calls `https://api.anthropic.com/api/oauth/usage`. That address is not a documented API and may change. The app never renews a login, so an account you haven't used for a few hours shows "login expired" until you start `claude` on it.

If the app was quit, reopen it from Spotlight (⌘Space → ClaudeSwitch) or just run `cs`.

## Notes

- Each config folder has its own settings, plugins, skills, MCP servers and history; they are not shared automatically.
- Logins are stored in the macOS Keychain per folder path. Renaming a folder means logging that account in again.
