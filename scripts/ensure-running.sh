#!/bin/bash
# Starts Utter in the background when it's installed but not running. Silent by design:
# SessionStart hook output would otherwise land in Claude's context.
APP="$HOME/Applications/Utter.app"
if [[ -d "$APP" ]] && ! pgrep -x Utter >/dev/null 2>&1; then
  open -g "$APP" >/dev/null 2>&1
fi
exit 0
