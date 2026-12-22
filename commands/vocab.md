---
description: Add names or jargon to Utter's vocabulary so they're spelled right
argument-hint: word or phrase, comma separated
allowed-tools: Bash(cat:*)
---

Current vocabulary (~/.utter/dictionary.txt):
!`cat "$HOME/.utter/dictionary.txt" 2>/dev/null || echo "(empty)"`

Add these terms, one per line, skipping any already present: $ARGUMENTS

If no terms were given, ask which ones to add. Use the Edit or Write tool on ~/.utter/dictionary.txt, then show the updated list. Utter reads the file on every dictation, so no restart is needed.
