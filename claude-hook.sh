#!/bin/sh
# Claude Code hook for Vigil. Keeps a small record per session in
# ~/.vigil/sessions so the app can list sessions and tell when they go idle.
#   <id>.state  "busy" | "idle" | "ended"; its modification time is the last event
#   <id>.meta   line 1: claude process id, line 2: working directory, line 3: last prompt
# Usage (event name in brackets):
#   claude-hook.sh prompt  [UserPromptSubmit]             working, remember the prompt
#   claude-hook.sh busy    [PreToolUse]                   working
#   claude-hook.sh idle    [Stop, StopFailure, Notification]  finished or waiting for you
#   claude-hook.sh end     [SessionEnd]                   session closed
# Never blocks or fails the session: always exits 0 and prints nothing.
dir="$HOME/.vigil/sessions"
[ -x /usr/bin/jq ] || exit 0
info=$(/usr/bin/jq -r '[.session_id // "", .cwd // "", ((.prompt // "") | tostring | .[0:80] | gsub("[\\s]+"; " "))] | @tsv' 2>/dev/null) || exit 0
tab=$(printf '\t')
id=${info%%"$tab"*}; rest=${info#*"$tab"}
cwd=${rest%%"$tab"*}; prompt=${rest#*"$tab"}
case "$id" in ''|*[!A-Za-z0-9_-]*) exit 0 ;; esac
mkdir -p "$dir" || exit 0
state="$dir/$id.state"; meta="$dir/$id.meta"

write_meta() {
  # Find the claude process that owns this hook, so the app can tell if it died.
  pid=""; p=$PPID; n=0
  while [ "$n" -lt 6 ] && [ -n "$p" ] && [ "$p" -gt 1 ]; do
    case "$(ps -o comm= -p "$p" 2>/dev/null)" in claude|*/claude) pid=$p; break ;; esac
    p=$(ps -o ppid= -p "$p" 2>/dev/null | tr -d ' '); n=$((n + 1))
  done
  printf '%s\n%s\n%s\n' "$pid" "$cwd" "$1" > "$meta"
}

case "$1" in
  prompt) write_meta "$prompt"; echo busy > "$state" ;;
  busy)   [ -f "$meta" ] || write_meta ""; echo busy > "$state" ;;
  idle)   [ -f "$meta" ] || write_meta ""
          # Keep the original time if already idle, so the idle clock isn't reset.
          [ "$(cat "$state" 2>/dev/null)" = idle ] || echo idle > "$state" ;;
  end)    [ -f "$state" ] && echo ended > "$state" ;;
esac
exit 0
