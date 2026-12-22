---
description: Build and install the Utter app (Apple Silicon Mac)
allowed-tools: Bash(*/install.sh)
---

Run `"${CLAUDE_PLUGIN_ROOT}/install.sh"` with the Bash tool (it can take a few minutes the first time: it sets up Python 3.12, installs MLX and downloads the ~2.5 GB Parakeet model).

When it finishes, tell the user:
1. Allow the microphone prompt.
2. Turn on Utter in System Settings > Privacy & Security > Accessibility (needed to see the hotkey and paste).
3. Hold Right ⌘, talk, release. Double-tap Right ⌘ for hands-free.
