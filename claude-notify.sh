#!/bin/bash
# Claude Code hook (Stop, PermissionRequest): a macOS notification that names the session.
# Clicking it brings the terminal forward and, inside tmux, focuses the session's pane.
# https://github.com/adkein/tmux-claude-notify

# Hooks may run with a minimal PATH, so add Homebrew's locations (Apple silicon, Intel)
PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"

for cmd in jq terminal-notifier; do
  if ! command -v "$cmd" >/dev/null; then
    echo "claude-notify: $cmd not found; install it with: brew install $cmd" >&2
    exit 1 # exit 1 is a non-blocking hook error; exit 2 would block Claude from stopping
  fi
done

input=$(cat)
field() { jq -r "$1 // empty" <<<"$input"; }

cwd=$(field .cwd)
event=$(field .hook_event_name)
session=$(field .session_id)

branch=$(git -C "$cwd" branch --show-current 2>/dev/null)
label="$(basename "$cwd")${branch:+ ($branch)}"

on_click=()
if [[ -n "$TMUX_PANE" ]] && command -v tmux >/dev/null; then
  tmux_info() { tmux display-message -p -t "$TMUX_PANE" "$1" 2>/dev/null; }
  # An auto-renamed window is named after the claude binary (a version number), so show session:index instead
  if [[ $(tmux_info '#{automatic-rename}') == 1 ]]; then
    window=$(tmux_info '#S:#I')
  else
    window=$(tmux_info '#W')
  fi
  label="${window:+$window · }$label"

  # Claude Code sets the pane title to the session's title, prefixed with a status glyph
  session_title=$(tmux_info '#{pane_title}')
  [[ $session_title =~ ^[^[:alnum:]]+\ (.*)$ ]] && session_title=${BASH_REMATCH[1]}

  # The pane id (e.g. %17) survives window renames and renumbering
  tmux_bin=$(command -v tmux)
  on_click=(-execute "$tmux_bin switch-client -t $TMUX_PANE \\; select-window -t $TMUX_PANE \\; select-pane -t $TMUX_PANE")

  # Visible = its window is the current one in an attached session, and no other pane is zoomed over it
  pane_visible=$(tmux_info '#{&&:#{session_attached},#{&&:#{window_active},#{||:#{pane_active},#{!:#{window_zoomed_flag}}}}}')
fi

case "$event" in
  PermissionRequest)
    tool=$(field .tool_name)
    msg="Needs permission: ${tool:-a tool}"
    sound=${CLAUDE_NOTIFY_PERMISSION_SOUND:-Morse} ;;
  *)
    msg="Finished responding"
    sound=${CLAUDE_NOTIFY_STOP_SOUND:-Basso} ;;
esac

# The hook inherits the bundle id of the terminal app that launched Claude Code (or the tmux server)
terminal_app=${CLAUDE_NOTIFY_TERMINAL_APP:-${__CFBundleIdentifier:-com.apple.Terminal}}
group="claude-${session:-$label}"

# Some macOS versions (seen on 14.7) print the front app's ASN with its low half in hex but no 0x
# (ASN:0x0-12012:), then read that half back as decimal, so the lookup finds nothing. Add the 0x.
front_asn=$(lsappinfo front | sed -E 's/^(ASN:0x[0-9a-fA-F]+-)([0-9a-fA-F]+:)$/\10x\2/')

# Already looking at the pane: sound only, and clear any notification it raised earlier
if [[ $pane_visible == 1 && $(lsappinfo info -only bundleid "$front_asn") == *"\"$terminal_app\""* ]]; then
  terminal-notifier -remove "$group" >/dev/null 2>&1
  afplay "/System/Library/Sounds/$sound.aiff" >/dev/null 2>&1 &
  exit 0
fi

# -group: a session's newer notification replaces its older one instead of stacking
terminal-notifier \
  -title "Claude Code" \
  -subtitle "$label" \
  -message "${session_title:+$session_title: }$msg" \
  -sound "$sound" \
  -group "$group" \
  -activate "$terminal_app" \
  "${on_click[@]}" \
  >/dev/null 2>&1

exit 0
