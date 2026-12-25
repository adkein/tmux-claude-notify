#!/bin/sh
# Claude Code hook inside a Docker sandbox (sbx): hands the payload to claude-notify-bridge.py on the Mac.
# Usage: claude-notify-sandbox.sh <bridge port>
# https://github.com/adkein/tmux-claude-notify

# Each `sbx run` or `sbx exec ... claude` starts claude with parent pid 0: find the one this hook runs under
pid=$$
while ppid=$(awk '/^PPid:/ { print $2 }' "/proc/$pid/status" 2>/dev/null) && [ "${ppid:-0}" -gt 0 ]; do
  pid=$ppid
done

# Mark the tmux pane showing this session: an OSC 7 (working directory report) sent to claude's terminal
# reaches the pane through sbx, and tmux keeps it as #{pane_path}, where the bridge looks for the token
token=$(od -An -N8 -tx1 /dev/urandom | tr -d ' \n')
case $(readlink "/proc/$pid/fd/0") in
  /dev/pts/*) printf '\033]7;file://claude-notify/%s\007' "$token" > "/proc/$pid/fd/0" 2>/dev/null ;;
  *) token= ;;
esac

# Goes through the sandbox's proxy, whose policy needs to allow POST localhost:<port>/notify
curl -fsS -m 3 -o /dev/null \
  -H "X-Claude-Sandbox: ${SANDBOX_NAME:-}" \
  -H "X-Claude-Token: $token" \
  -H "X-Tmux-Pane: ${TMUX_PANE:-}" \
  --data-binary @- "http://host.docker.internal:${1:-7381}/notify" 2>/dev/null

exit 0 # never hold Claude up when the bridge isn't running
