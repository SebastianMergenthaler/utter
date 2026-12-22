---
description: Show whether Utter is running, its settings and recent transcriptions
allowed-tools: Bash(pgrep:*), Bash(tail:*), Bash(defaults:*)
---

!`pgrep -x Utter >/dev/null && echo "running" || echo "not running"`
!`defaults read dev.utter.app 2>/dev/null || echo "default settings"`
!`tail -n 15 "$HOME/Library/Logs/Utter.log" 2>/dev/null`

Summarise in a few lines: running or not, hotkey, cleanup on or off, AI prompting mode on or off (promptMode) and its model (promptModel, default sonnet), and the speed of the last few dictations (asr and llm milliseconds from the log). Mention any errors in the log.
