# Claude Code account switcher for zsh. Source this from ~/.zshrc.
# `cs` shows the active account, `cs <name>` switches; plain `claude` then uses it.
# Account "main" = default ~/.claude; every ~/.claude_<name> folder is account <name>.
_claude_accounts() { local -a d=(~/.claude_*(N/:t)); echo main ${d#.claude_}; }
cs() {
  local -a accts=($(_claude_accounts))
  pgrep -x ClaudeSwitch >/dev/null || open -a ~/Applications/ClaudeSwitch.app 2>/dev/null  # relaunch the menu bar app if it was quit
  local f=~/.claude_active
  if [ -z "$1" ]; then
    echo "Active: $(cat $f 2>/dev/null || echo main)   (choices: ${accts[*]})"
    return
  fi
  if (( ! ${accts[(Ie)$1]} )); then
    echo "Unknown account '$1'. Choices: ${accts[*]}"; return 1
  fi
  echo "$1" > $f && echo "Claude account -> $1"
}
function claude {
  local a=$(cat ~/.claude_active 2>/dev/null || echo main)
  if [ "$a" = main ]; then
    command claude "$@"
  else
    CLAUDE_CONFIG_DIR=~/.claude_$a command claude "$@"
  fi
}
