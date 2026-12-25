#!/bin/bash
# Installs claude-notify.sh into ~/.claude/hooks and registers it for the Stop and
# PermissionRequest hooks in ~/.claude/settings.json. Safe to re-run.
#
#   ./install.sh                   Claude Code running on the Mac
#   ./install.sh --sbx             Claude Code running in Docker sandboxes (sbx run claude)
set -euo pipefail

PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
here=$(cd "$(dirname "$0")" && pwd)
hooks_dir="$HOME/.claude/hooks"

# Appends to any existing hooks for these events rather than replacing them; skips an event already set up
# shellcheck disable=SC2016 # a jq program; $cmd is jq's
add_hooks='
  def add_hook(event):
    if ([.hooks[event][]?.hooks[]?.command] | index($cmd)) then .
    else .hooks[event] = ((.hooks[event] // []) + [{"hooks": [{"type": "command", "command": $cmd}]}])
    end;
  add_hook("Stop") | add_hook("PermissionRequest")'

require() {
  for cmd in "$@"; do
    command -v "$cmd" >/dev/null || { echo "Missing $cmd. Install it with: brew install $cmd" >&2; exit 1; }
  done
}

install_script() {
  mkdir -p "$hooks_dir"
  install -m 755 "$here/$1" "$hooks_dir/$1"
  echo "Installed $hooks_dir/$1"
}

install_local() {
  local settings="$HOME/.claude/settings.json"
  install_script claude-notify.sh

  [[ -f "$settings" ]] || echo '{}' > "$settings"
  jq empty "$settings" || { echo "$settings is not valid JSON; fix it and re-run." >&2; exit 1; }
  local backup
  backup="$settings.bak.$(date +%Y%m%d%H%M%S)"
  cp "$settings" "$backup"
  # shellcheck disable=SC2088 # Claude Code expands the ~ when it runs the hook
  jq --arg cmd "~/.claude/hooks/claude-notify.sh" "$add_hooks" "$backup" > "$settings"
  echo "Registered the Stop and PermissionRequest hooks in $settings (backup: $backup)"

  echo
  echo "Sending a test notification..."
  echo '{"hook_event_name":"Stop","cwd":"'"$here"'","session_id":"install-test"}' | "$hooks_dir/claude-notify.sh"
  echo "If no notification appeared, allow notifications for terminal-notifier in System Settings > Notifications."
}

install_sbx() {
  local port=${CLAUDE_NOTIFY_BRIDGE_PORT:-7381}
  local label=io.github.adkein.claude-notify-bridge
  local plist="$HOME/Library/LaunchAgents/$label.plist"
  local terminal_app=${CLAUDE_NOTIFY_TERMINAL_APP:-${__CFBundleIdentifier:-com.apple.Terminal}}
  local python
  require sbx
  python=$(command -v python3) || { echo "Missing python3." >&2; exit 1; }
  [[ $port =~ ^[0-9]+$ ]] || { echo "CLAUDE_NOTIFY_BRIDGE_PORT must be a number." >&2; exit 1; }

  install_script claude-notify.sh
  install_script claude-notify-bridge.py
  install_script claude-notify-sandbox.sh

  mkdir -p "$(dirname "$plist")" "$HOME/Library/Logs"
  cat > "$plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$label</string>
  <key>ProgramArguments</key>
  <array><string>$python</string><string>$hooks_dir/claude-notify-bridge.py</string></array>
  <key>EnvironmentVariables</key>
  <dict>
    <key>CLAUDE_NOTIFY_BRIDGE_PORT</key><string>$port</string>
    <key>CLAUDE_NOTIFY_TERMINAL_APP</key><string>$terminal_app</string>
  </dict>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>StandardErrorPath</key><string>$HOME/Library/Logs/claude-notify-bridge.log</string>
</dict>
</plist>
EOF
  # With an empty label, bootout would end the whole GUI session
  launchctl bootout "gui/$(id -u)/${label:?}" 2>/dev/null || true
  launchctl bootstrap "gui/$(id -u)" "$plist"
  echo "Started the bridge on 127.0.0.1:$port ($plist)"
  echo "Within 15 seconds it adds the hook to every running claude sandbox, and to new ones as they start."

  # The sandbox proxy delivers host.docker.internal requests to the Mac's localhost, and checks its policy against that
  if grep -Eq "localhost:${port}[[:space:]].*POST[[:space:]]+/notify" <<<"$(sbx policy inspect local-policy 2>/dev/null)"; then
    echo "The sandbox network policy already allows POST localhost:$port/notify"
  else
    sbx policy allow network "localhost:$port" --method POST --path /notify
  fi

  echo
  echo "Sending a test notification through the bridge..."
  sleep 1
  curl -fsS -m 5 -o /dev/null -H "X-Claude-Sandbox: install-test" \
    --data '{"hook_event_name":"Stop","session_id":"install-test"}' "http://127.0.0.1:$port/notify" \
    || { echo "The bridge didn't answer; see ~/Library/Logs/claude-notify-bridge.log" >&2; exit 1; }
  echo "If no notification appeared, allow notifications for terminal-notifier in System Settings > Notifications."
}

require jq terminal-notifier
case "${1:-}" in
  "") install_local ;;
  --sbx) install_sbx ;;
  *) echo "Usage: $0 [--sbx]" >&2; exit 2 ;;
esac
