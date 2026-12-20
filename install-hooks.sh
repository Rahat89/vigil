#!/bin/zsh
# Adds Vigil's session hooks to Claude Code, Codex CLI and Gemini CLI.
#   ./install-hooks.sh                 every tool whose config folder exists
#   ./install-hooks.sh claude codex    only the tools named
#   ./install-hooks.sh --remove        take Vigil's hooks out again
# Existing hooks are kept. Each changed file is first copied to <file>.vigil-backup.
set -euo pipefail
HOOK="${0:A:h}/session-hook.sh"
[[ -x /usr/bin/jq ]] || { echo "jq is required (/usr/bin/jq ships with macOS 15 and later)"; exit 1; }

remove=false; tools=()
for arg in "$@"; do
  case "$arg" in
    --remove) remove=true ;;
    claude|codex|gemini) tools+=("$arg") ;;
    *) echo "unknown argument: $arg"; exit 1 ;;
  esac
done
if (( ${#tools} == 0 )); then
  [[ -d ~/.claude ]] && tools+=(claude)
  [[ -d ~/.codex ]] && tools+=(codex)
  [[ -d ~/.gemini ]] && tools+=(gemini)
fi

# tool -> config file, timeout unit, and "HookEvent=vigil-event" pairs
typeset -A file events
file[claude]=~/.claude/settings.json
file[codex]=~/.codex/hooks.json
file[gemini]=~/.gemini/settings.json
events[claude]="UserPromptSubmit=prompt PreToolUse=busy Stop=idle StopFailure=idle Notification=idle SessionEnd=end"
events[codex]="UserPromptSubmit=prompt PreToolUse=busy PermissionRequest=idle Stop=idle SessionEnd=end"
events[gemini]="BeforeAgent=prompt BeforeTool=busy AfterAgent=idle Notification=idle SessionEnd=end"

for tool in $tools; do
  f=${file[$tool]}
  mkdir -p "${f:h}"
  [[ -s $f ]] || echo '{}' > "$f"
  cp "$f" "$f.vigil-backup"
  # Gemini counts timeouts in milliseconds; Codex allows at most 3 seconds for SessionEnd.
  jq --arg hook "$HOOK" --arg tool "$tool" --arg pairs "${events[$tool]}" --argjson remove $remove '
    def ours: any(.hooks[]?; (.command // "") | contains("session-hook.sh"));
    def timeout($event):
      if $tool == "gemini" then 5000 elif $tool == "codex" and $event == "SessionEnd" then 3 else 5 end;
    .hooks = reduce ($pairs | split(" ")[] | split("=")) as [$event, $kind] (.hooks // {};
      .[$event] = ((.[$event] // []) | map(select(ours | not)))
      | if $remove then (if .[$event] == [] then del(.[$event]) else . end)
        else .[$event] += [{hooks: [{type: "command",
                                     command: ("\"" + $hook + "\" " + $tool + " " + $kind),
                                     timeout: timeout($event)}]}]
        end)
    | if .hooks == {} then del(.hooks) else . end
  ' "$f.vigil-backup" > "$f.vigil-new"
  mv "$f.vigil-new" "$f"
  echo "${tool}: $($remove && echo removed from || echo installed in) $f"
done
if ! $remove && (( ${tools[(Ie)codex]} )); then
  echo "Codex skips new hooks until you trust them: run /hooks inside Codex once."
fi
