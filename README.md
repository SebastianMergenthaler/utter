# Utter

[Website](https://utter-dictation.vercel.app) · MIT licensed · macOS 13+ on Apple Silicon

Hold a key, talk, let go. Utter turns your speech into clean, structured text and pastes it wherever your cursor is: the Claude Code prompt, a terminal, Slack, anywhere.

- **On-device speech recognition** with NVIDIA Parakeet TDT v3 on Apple's MLX (8-bit, 0.8 GB in memory): about 0.3 s for 10 s of speech on an M2, in 25 European languages (English, German, Dutch, Polish, French, Spanish and more), detected automatically.
- **Cleanup by Claude**: filler words go, self-corrections are applied ("at 2, no wait, 3" → "at 3"), spoken lists become real lists, and "app dot py" becomes `app.py`.
- **AI prompting mode**: say "activate AI prompting mode" and your rambling turns into a lean, structured prompt for Claude Opus, Sonnet and other frontier models.
- **Uses your Claude Code login.** No API key needed; if you have one, Utter uses it for even faster cleanup.
- **Ships as a Claude Code plugin** that starts Utter with every session and adds `/utter:*` commands.

## Use it

| Action | What happens |
| --- | --- |
| Hold **Right ⌘**, talk, release | Transcribes, cleans up and pastes |
| Double-tap **Right ⌘** | Hands-free: keeps listening until you tap Right ⌘ again |
| Right ⌘ plus any other key | Works as a normal shortcut; nothing is recorded |
| Click the pill | Cancels the dictation; nothing is pasted |
| Say "activate AI prompting mode" | Switches to AI prompting mode (stays on until you say "exit AI prompting mode") |

A small pill at the bottom of the screen shows your voice level while recording (with a red dot in hands-free mode) and three dots while it works. Your clipboard is restored after each paste. Hands-free stops by itself after 30 seconds without speech, and no recording runs longer than 5 minutes.

USB and Bluetooth microphones can take most of a second to wake up, so the microphone stays on for a minute after each dictation (you'll see the orange dot), keeping the last 0.3 s in memory so a quick next dictation catches your first word. That audio is never saved. Turn it off with **Keep the mic ready for a minute** in the menu.

The menu bar icon lets you switch the hotkey (Right ⌘, Right ⌥ or Fn), turn Claude cleanup off for raw transcripts, pin a language, copy the last transcript, edit your vocabulary and turn on launch at login.

## AI prompting mode

Say **"activate AI prompting mode"** at the start of a dictation, alone or followed by your request. From then on every dictation is rewritten as a prompt instead of just cleaned up, until you say **"exit AI prompting mode"** (or "back to normal mode"). You can also flip it in the menu. While it's on, the pill turns violet with an **AI** tag and the menu bar icon becomes sparkles. The mode is remembered across restarts.

The rewrite follows current prompting guidance for Claude-class models:

- **Faithful first.** Every requirement, name, number, path and preference you said is kept; nothing is invented (no made-up personas, examples or success criteria).
- **Direct.** The prompt opens with the task and the deliverable, then the context, keeping your reasons because models apply instructions better when they know why.
- **Lean.** Filler, hedging, thinking out loud, discarded corrections and politeness are cut, in full sentences rather than telegraphic notes. There's no boilerplate like "You are an expert" or "think step by step", no shouting in capitals, and never a request to write out reasoning, which current models can refuse.
- **Sized to the request.** A simple ask stays one to three sentences. A multi-part ask gets a goal line and a numbered list. A long ask that mixes background, task, constraints and output gets XML sections (`<context>`, `<task>`, `<requirements>`, `<output_format>`, `<done_when>`).
- **Precise.** File names, commands and identifiers go in backticks.
- **Explicit about the result.** Current models default to short answers and simple visuals, so length, hard limits, detail and polish you asked for are spelled out.
- **Checkable.** How you said to check the work becomes the definition of done, and "just do it" becomes an instruction to work through without checking in.
- **English.** Prompts are written in English, which uses the fewest tokens, even when you speak German, Dutch or Polish. Quoted copy stays in its original language, and if you ask for an answer in another language, the prompt says so.

Example, spoken in about 20 seconds:

> "Activate AI prompting mode. Okay so um in the utter project I want you to add a history window, like, that shows the last twenty dictations, no wait, the last fifty, with the raw text and the cleaned text side by side, and a copy button on each, and keep it simple, native AppKit, no SwiftUI, and uh when you're done build it and make sure it compiles."

Pasted 3.5 s after release:

```
In the Utter project, add a history window that shows the last 50 dictations. Show the raw text and the clean text side by side for each entry, and put a copy button on each one. Keep the implementation simple.

Use native AppKit, not SwiftUI.

When you're done, build the project and make sure it compiles.
```

Prompts are rewritten by **Haiku**, about a second faster than Sonnet. The rules follow Anthropic's prompting guides for Claude Opus 5.5 and 5.6 and OpenAI's guide for GPT-6.3 Astra. For the most polished prompts, switch to Sonnet under **Prompt rewriting model** in the menu.

## Install

Needs an Apple Silicon Mac on macOS 13 or later, and [Claude Code](https://claude.com/claude-code) for cleanup.

```bash
git clone https://github.com/SebastianMergenthaler/utter.git
cd utter
./install.sh
```

The installer sets up a private Python 3.12 runtime in `~/.utter`, downloads the speech model (about 2.5 GB, once), builds `Utter.app` into `~/Applications` and starts it. Then:

1. Allow microphone access when asked.
2. Turn on **Utter** in System Settings → Privacy & Security → Accessibility. It needs this to notice the hotkey and to paste.

By default each rebuild gets a new ad-hoc signature, and macOS forgets the Accessibility permission. To avoid that, create a local signing certificate once before installing:

```bash
./scripts/make-signing-cert.sh
```

It lives in its own keychain in `~/.utter` (no login password involved), and the installer signs every build with it, so macOS keeps recognising Utter.

### As a Claude Code plugin

```bash
claude plugin marketplace add SebastianMergenthaler/utter
claude plugin install utter@utter
```

| Command | Does |
| --- | --- |
| `/utter:setup` | Runs the installer |
| `/utter:start` | Starts Utter (also happens automatically when a session starts) |
| `/utter:stop` | Quits Utter |
| `/utter:status` | Shows settings and the speed of recent dictations |
| `/utter:vocab Supabase, Tailwind` | Teaches Utter names and jargon |

## How it works

```
Right ⌘ down ──► AVAudioEngine records 16 kHz mono ──► a spare `claude -p` starts warming up
Right ⌘ up   ──► Parakeet transcribes (~0.3 s) ──► Claude Haiku cleans it up (~1.5–2.5 s) ──► ⌘V
```

- `app/main.swift`: the menu bar app. Global hotkey, recording, the overlay pill, and pasting.
- `worker/worker.py`: a long-lived Python process that keeps the model in memory and talks to the app over JSON lines on stdin and stdout.
- Claude Code needs about a second to start, so while you talk the worker keeps a spare `claude -p` process ready and replaces it every two seconds (an idle one stops waiting for input after about three).
- On a Mac short of memory, macOS swaps an idle speech model out and the next dictation waits for it. The worker runs a tiny inference every 30 seconds to keep the model resident, and another as soon as you press the key.

Short utterances (under four words) skip Claude and paste immediately. If Claude is unreachable, the raw transcript is pasted with filler words removed.

### Faster cleanup with an API key

Put an Anthropic API key in `~/.utter/anthropic_key` and Utter calls the API directly instead of going through Claude Code. Cleanup then takes about half a second.

### Whisper instead of Parakeet

For languages Parakeet doesn't cover, use an MLX Whisper model. Whisper is slower here (about 2 s per clip on an M2) but uses your vocabulary as a prompt:

```bash
launchctl setenv UTTER_MODEL mlx-community/whisper-large-v3-turbo   # then restart Utter
```

## Website

`site/` holds the two-page landing site at https://utter-dictation.vercel.app: plain static files with no build step, so any static host works. Preview it at http://localhost:4321 with:

```bash
python3 scripts/serve-site.py
```

The preview server only listens on this Mac and turns caching off, so a reload always shows your latest edits. If you deploy it to Vercel, `site/.vercelignore` keeps env files and dotfiles out of the upload.

## Files

| Path | What |
| --- | --- |
| `~/.utter/dictionary.txt` | Your vocabulary, one term per line |
| `~/.utter/venv` | The Python runtime |
| `~/Library/Logs/Utter.log` | Log with the timings and text of every dictation, kept on your Mac |

Test the speech pipeline without the app:

```bash
~/.utter/venv/bin/python worker/selftest.py "um so can you fix the bug in app dot py"
~/.utter/venv/bin/python worker/selftest.py "activate AI prompting mode, um, write tests for the parser"
```

## Privacy

Audio never leaves your Mac. Only the transcript is sent to Claude for cleanup; turn cleanup off in the menu to keep everything local. Transcripts are also written to the local log (`~/Library/Logs/Utter.log`), which you can delete at any time.

## License

MIT
