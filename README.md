<img src="docs/img/icon.png" width="96" alt="">

# Vigil

Close the lid. The work keeps going.

Vigil is a small macOS menu bar app that keeps a MacBook awake with the lid
closed, then lets it sleep again once your coding agents are done, so you don't
come back to a dead battery.

**Docs: https://rahat89.github.io/vigil/**

<img src="docs/img/on.png" width="300" alt="The Vigil window while on, listing sessions from Claude Code, Codex, Gemini and Ollama">

## What it does

- **Stay awake, lid closed** — one switch that flips `pmset -a disablesleep`.
- **Menu bar icon** — shown only while Vigil is on.
- **Timer** — turn off after 15 or 30 minutes, or 1, 2 or 4 hours.
- **Session watching** — tick the sessions you are waiting on (Claude Code,
  Codex CLI, Gemini CLI, or the local Ollama server). Vigil turns off once every
  ticked one has been idle for 10 minutes.

## Install

Needs an Apple silicon Mac on macOS 14 or later and the Xcode command line
tools (`xcode-select --install`). Session watching also needs `/usr/bin/jq`,
which ships with macOS 15 and later.

```sh
git clone https://github.com/Rahat89/vigil.git
cd vigil
./build.sh --install     # builds Vigil.app and copies it to ~/Applications
./install-hooks.sh       # optional: lets Vigil see your agent sessions
open ~/Applications/Vigil.app
```

Keep the cloned folder where it is: the hooks call `session-hook.sh` from it.
If you move it, run `./install-hooks.sh` again.

## Use it

1. Open Vigil and flip the switch. macOS asks for your password.
2. In the "Turn off automatically" card, click **Set up…** once. After that
   Vigil can switch on and off without a password, which is what lets it turn
   off while you are away.
3. Pick a timer, tick the sessions to wait for, or both. Whichever happens
   first wins.
4. Close the window and the lid. Vigil stays in the menu bar.

Close the window rather than choosing Quit: automatic turn-off only runs while
Vigil is running.

## Session hooks

`./install-hooks.sh` adds Vigil's hooks to each tool it finds, keeps your
existing hooks, and saves a backup of every file it changes. Name tools to
limit it (`./install-hooks.sh claude codex`); `--remove` takes them out again.

| Tool | Config file | After installing |
| --- | --- | --- |
| Claude Code | `~/.claude/settings.json` | Open sessions may need a restart or one visit to `/hooks` |
| Codex CLI | `~/.codex/hooks.json` | Run `/hooks` in Codex once and trust the Vigil entries |
| Gemini CLI | `~/.gemini/settings.json` | Start a new session |

Each hook runs `session-hook.sh <tool> <event>`, which records the session's
state in `~/.vigil/sessions`:

| Vigil event | Claude Code | Codex | Gemini |
| --- | --- | --- | --- |
| `prompt` | UserPromptSubmit | UserPromptSubmit | BeforeAgent |
| `busy` | PreToolUse | PreToolUse | BeforeTool |
| `idle` | Stop, StopFailure, Notification | Stop, PermissionRequest | AfterAgent, Notification |
| `end` | SessionEnd | SessionEnd | SessionEnd |

A session counts as idle when the agent finishes its turn, stops on an error,
is waiting for you, or its process has exited.

## Local models (Ollama)

Local models have no sessions, so the Ollama server is a single row, shown
whenever it is running. It counts as working while any model is loaded
(`/api/ps`) and idle once none is. Ollama unloads a model 5 minutes after its
last request by default, so the turn-off comes about 15 minutes after the last
request. If `OLLAMA_KEEP_ALIVE` keeps models loaded forever, this row never
goes idle.

## The one-time setup

`pmset` needs root. The **Set up…** button installs `/etc/sudoers.d/vigil`,
which allows exactly two commands without a password:
`pmset -a disablesleep 0` and `pmset -a disablesleep 1`.

## Limits

- "Quit" leaves the stay-awake setting on, with no icon to remind you.
- The setting survives a restart but the app does not launch at login.
- A session that ends its turn while a background task is still running counts
  as idle.

## Uninstall

Turn Vigil off first, then:

```sh
./install-hooks.sh --remove
sudo rm /etc/sudoers.d/vigil
rm -rf ~/Applications/Vigil.app ~/.vigil
```

`legacy-applet.applescript` is the original AppleScript version, kept for reference.
