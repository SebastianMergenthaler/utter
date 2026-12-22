---
description: Start Utter voice dictation (installs it first if needed)
allowed-tools: Bash(*/scripts/ensure-running.sh), Bash(pgrep:*), Bash(test:*)
---

!`test -d "$HOME/Applications/Utter.app" && echo installed || echo missing`
!`"${CLAUDE_PLUGIN_ROOT}/scripts/ensure-running.sh"; sleep 1; pgrep -x Utter >/dev/null && echo "Utter running" || echo "Utter not running"`

If Utter is installed and running, tell the user in one line: hold Right ⌘ and speak, release to paste; double-tap Right ⌘ for hands-free.
If it is missing, offer to run `/utter:setup`.
