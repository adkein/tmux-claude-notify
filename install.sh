#!/bin/bash
# Installs claude-notify.sh into ~/.claude/hooks and registers it for the Stop and
# PermissionRequest hooks in ~/.claude/settings.json. Safe to re-run.
set -euo pipefail

PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
here=$(cd "$(dirname "$0")" && pwd)
hooks_dir="$HOME/.claude/hooks"
settings="$HOME/.claude/settings.json"
command_path="~/.claude/hooks/claude-notify.sh"

for cmd in jq terminal-notifier; do
  command -v "$cmd" >/dev/null || { echo "Missing $cmd. Install it with: brew install $cmd" >&2; exit 1; }
done

mkdir -p "$hooks_dir"
install -m 755 "$here/claude-notify.sh" "$hooks_dir/claude-notify.sh"
echo "Installed $hooks_dir/claude-notify.sh"

[[ -f "$settings" ]] || echo '{}' > "$settings"
jq empty "$settings" || { echo "$settings is not valid JSON; fix it and re-run." >&2; exit 1; }

backup="$settings.bak.$(date +%Y%m%d%H%M%S)"
cp "$settings" "$backup"

# Appends to any existing hooks for these events rather than replacing them; skips an event already set up
jq --arg cmd "$command_path" '
  def add_hook(event):
    if ([.hooks[event][]?.hooks[]?.command] | index($cmd)) then .
    else .hooks[event] = ((.hooks[event] // []) + [{"hooks": [{"type": "command", "command": $cmd}]}])
    end;
  add_hook("Stop") | add_hook("PermissionRequest")
' "$backup" > "$settings"

echo "Registered the Stop and PermissionRequest hooks in $settings (backup: $backup)"
echo
echo "Sending a test notification..."
echo '{"hook_event_name":"Stop","cwd":"'"$here"'","session_id":"install-test"}' | "$hooks_dir/claude-notify.sh"
echo "If no notification appeared, allow notifications for terminal-notifier in System Settings > Notifications."
