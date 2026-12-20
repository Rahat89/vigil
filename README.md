# Vigil

A small macOS menu bar app that keeps a MacBook awake with the lid closed, and
turns itself off again so the battery doesn't drain.

- **Toggle** — flips `pmset -a disablesleep`. A status window shows the current
  state and whether you are on battery.
- **Menu bar icon** — shown only while Vigil is on.
- **Timer** — turn off after 15 or 30 minutes, or 1, 2 or 4 hours.
- **Claude Code sessions** — tick the sessions you are waiting on; Vigil turns
  off once every ticked session has been idle for 10 minutes.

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

## Claude Code hooks

`claude-hook.sh` records each session's state in `~/.vigil/sessions`. Add it to
`~/.claude/settings.json` (adjust the path to where this repo lives):

```json
{
  "hooks": {
    "UserPromptSubmit": [{ "hooks": [{ "type": "command", "command": "\"$HOME/Helpers/vigil/claude-hook.sh\" prompt", "timeout": 5 }] }],
    "PreToolUse":       [{ "hooks": [{ "type": "command", "command": "\"$HOME/Helpers/vigil/claude-hook.sh\" busy", "timeout": 5 }] }],
    "Stop":             [{ "hooks": [{ "type": "command", "command": "\"$HOME/Helpers/vigil/claude-hook.sh\" idle", "timeout": 5 }] }],
    "StopFailure":      [{ "hooks": [{ "type": "command", "command": "\"$HOME/Helpers/vigil/claude-hook.sh\" idle", "timeout": 5 }] }],
    "Notification":     [{ "hooks": [{ "type": "command", "command": "\"$HOME/Helpers/vigil/claude-hook.sh\" idle", "timeout": 5 }] }],
    "SessionEnd":       [{ "hooks": [{ "type": "command", "command": "\"$HOME/Helpers/vigil/claude-hook.sh\" end", "timeout": 5 }] }]
  }
}
```

A session counts as idle when Claude finishes its turn, stops on an error, or
is waiting for you (a permission prompt or a question). A session whose
`claude` process has exited counts as idle too. The hook needs `/usr/bin/jq`.

## Limits

- Automatic turn-off only runs while Vigil is running; "Quit" leaves the
  setting on.
- A session that ends its turn while a background task is still running counts
  as idle.

`legacy-applet.applescript` is the original AppleScript version, kept for reference.
