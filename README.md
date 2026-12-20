# Vigil

A small macOS menu bar app that keeps a MacBook awake with the lid closed, and
turns itself off again so the battery doesn't drain.

- **Toggle** — flips `pmset -a disablesleep`. A status window shows the current
  state and whether you are on battery.
- **Menu bar icon** — shown only while Vigil is on.
- **Timer** — turn off after 15 or 30 minutes, or 1, 2 or 4 hours.
- **Sessions** — tick the coding-agent sessions you are waiting on (Claude
  Code, Codex CLI, Gemini CLI) or the local Ollama server; Vigil turns off once
  every ticked one has been idle for 10 minutes.

## Build

Requires the Xcode command line tools (Apple silicon, macOS 14 or later).

```sh
./build.sh            # builds build/Vigil.app
./build.sh --install  # also copies it to ~/Applications
```

## Turning off without a password

`pmset` needs root, so by default every toggle shows the macOS password prompt.
The automatic turn-off cannot work that way, so the app offers a one-time
"Set up…" button. It installs `/etc/sudoers.d/vigil`, which allows exactly two
commands without a password: `pmset -a disablesleep 0` and
`pmset -a disablesleep 1`. Remove it with `sudo rm /etc/sudoers.d/vigil`.

## Session hooks

`session-hook.sh <tool> <event>` records each session's state in
`~/.vigil/sessions`. Each tool calls it from its own hook config (adjust the
path to where this repo lives). A command looks like
`"$HOME/Helpers/vigil/session-hook.sh" claude prompt`.

| Vigil event | Claude Code (`~/.claude/settings.json`) | Codex (`~/.codex/hooks.json`) | Gemini (`~/.gemini/settings.json`) |
| --- | --- | --- | --- |
| `prompt` | UserPromptSubmit | UserPromptSubmit | BeforeAgent |
| `busy` | PreToolUse | PreToolUse | BeforeTool |
| `idle` | Stop, StopFailure, Notification | Stop, PermissionRequest | AfterAgent, Notification |
| `end` | SessionEnd | SessionEnd | SessionEnd |

All three use the same shape:

```json
{ "hooks": { "Stop": [{ "hooks": [{ "type": "command", "command": "\"$HOME/Helpers/vigil/session-hook.sh\" claude idle", "timeout": 5 }] }] } }
```

Timeouts are seconds for Claude Code and Codex (Codex allows at most 3 for
SessionEnd) and milliseconds for Gemini. Codex skips new hooks until you trust
them with `/hooks` inside Codex.

A session counts as idle when the agent finishes its turn, stops on an error,
or is waiting for you (a permission prompt or a question). A session whose
process has exited counts as idle too. The hook needs `/usr/bin/jq`.

## Local models (Ollama)

Local models have no sessions, so the Ollama server is a single row. It counts
as working while any model is loaded (`/api/ps`) and idle once none is. Ollama
unloads a model 5 minutes after its last request by default, so the turn-off
comes about 15 minutes after the last request. If `OLLAMA_KEEP_ALIVE` keeps
models loaded forever, this row never goes idle.

## Limits

- Automatic turn-off only runs while Vigil is running; "Quit" leaves the
  setting on.
- A session that ends its turn while a background task is still running counts
  as idle.

`legacy-applet.applescript` is the original AppleScript version, kept for reference.
