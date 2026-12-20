#!/bin/sh
# Session hook for Vigil, shared by Claude Code, Codex CLI and Gemini CLI.
# Keeps a small record per session in ~/.vigil/sessions so the app can list
# sessions and tell when they go idle.
#   <id>.state  "busy" | "idle" | "ended"; its modification time is the last event
#   <id>.meta   line 1: agent process id, 2: working directory, 3: last prompt, 4: tool
#
# Usage: session-hook.sh <tool> <event>
#   tool   claude | codex | gemini
#   event  prompt  a prompt was submitted: working, remember the prompt
#          busy    a tool is about to run: working
#          idle    the turn finished, or the agent is waiting for you
#          end     the session closed
# Never blocks or fails the session: always exits 0.
tool=$1; event=$2
# Gemini expects JSON on stdout; Claude Code and Codex expect nothing.
[ "$tool" = gemini ] && trap 'echo "{}"' EXIT
dir="$HOME/.vigil/sessions"
[ -x /usr/bin/jq ] || exit 0
info=$(/usr/bin/jq -r '[.session_id // "", .cwd // "", ((.prompt // "") | tostring | .[0:80] | gsub("[\\s]+"; " "))] | @tsv' 2>/dev/null) || exit 0
tab=$(printf '\t')
id=${info%%"$tab"*}; rest=${info#*"$tab"}
cwd=${rest%%"$tab"*}; prompt=${rest#*"$tab"}
case "$id" in ''|*[!A-Za-z0-9_-]*) exit 0 ;; esac
case "$tool" in
  claude) names="claude" ;;
  codex)  names="codex" ;;
  gemini) names="gemini node" ;;
  *) exit 0 ;;
esac
mkdir -p "$dir" || exit 0
id="$tool-$id"
state="$dir/$id.state"; meta="$dir/$id.meta"

write_meta() {
  # Find the agent process that owns this hook, so the app can tell if it died.
  pid=""; p=$PPID; n=0
  while [ -z "$pid" ] && [ "$n" -lt 6 ] && [ -n "$p" ] && [ "$p" -gt 1 ]; do
    comm=$(ps -o comm= -p "$p" 2>/dev/null); comm=${comm##*/}
    for name in $names; do [ "$comm" = "$name" ] && pid=$p; done
    p=$(ps -o ppid= -p "$p" 2>/dev/null | tr -d ' '); n=$((n + 1))
  done
  printf '%s\n%s\n%s\n%s\n' "$pid" "$cwd" "$1" "$tool" > "$meta"
}

case "$event" in
  prompt) write_meta "$prompt"; echo busy > "$state" ;;
  busy)   [ -f "$meta" ] || write_meta ""; echo busy > "$state" ;;
  idle)   [ -f "$meta" ] || write_meta ""
          # Keep the original time if already idle, so the idle clock isn't reset.
          [ "$(cat "$state" 2>/dev/null)" = idle ] || echo idle > "$state" ;;
  end)    [ -f "$state" ] && echo ended > "$state" ;;
esac
exit 0
