#!/usr/bin/env python3
"""Relays Claude Code hook events from Docker sandboxes (sbx) to claude-notify.sh on the Mac.

claude-notify-sandbox.sh, the hook inside a sandbox, writes a one-off token to its session's
terminal, which tmux keeps as the pane's #{pane_path}, and POSTs the payload here with that
token. The bridge finds the pane holding the token and runs claude-notify.sh as if the hook had
run in that pane.

It also keeps the hook installed in every running claude sandbox.
https://github.com/adkein/tmux-claude-notify

  claude-notify-bridge.py                serve (what the LaunchAgent runs)
  claude-notify-bridge.py --remove-hooks remove the hook from every running claude sandbox
"""
import json
import os
import re
import subprocess
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

PORT = int(os.environ.get("CLAUDE_NOTIFY_BRIDGE_PORT", "7381"))
HERE = os.path.dirname(os.path.abspath(__file__))
NOTIFY = os.path.expanduser(
    os.environ.get("CLAUDE_NOTIFY_SCRIPT", os.path.join(HERE, "claude-notify.sh"))
)
SANDBOX_HOOK = os.path.join(HERE, "claude-notify-sandbox.sh")
MAX_BODY = 64 * 1024
SANDBOX_NAME = re.compile(r"[A-Za-z0-9][A-Za-z0-9.-]{1,62}")
TOKEN = re.compile(r"[0-9a-f]{16}")
PANE_ID = re.compile(r"%[0-9]+")
SCAN_SECONDS = 15
RECHECK_SECONDS = 600
os.environ["PATH"] = "/opt/homebrew/bin:/usr/local/bin:" + os.environ.get("PATH", "")


def output(cmd):
    try:
        return subprocess.run(cmd, capture_output=True, text=True, timeout=20).stdout
    except (OSError, subprocess.TimeoutExpired):
        return ""


def claude_sandboxes():
    """{name: [workspaces]} for every running local sandbox of the claude agent."""
    try:
        listed = json.loads(output(["sbx", "ls", "--json"]) or "[]")
    except ValueError:
        return {}
    return {
        s["name"]: s.get("workspaces") or []
        for s in (listed if isinstance(listed, list) else [])
        if s.get("agent") == "claude" and s.get("status") == "running"
    }


def tmux_panes():
    """{pane_id: pane_path} across every tmux session."""
    panes = {}
    for line in output(["tmux", "list-panes", "-a", "-F", "#{pane_id} #{pane_path}"]).splitlines():
        pane, _, path = line.partition(" ")
        panes[pane] = path
    return panes


def pane_for(token, pane_hint):
    if token:
        marker = f"file://claude-notify/{token}"
        # The token travels sbx -> terminal -> tmux and may land a moment after the POST
        for _ in range(20):
            for pane, path in tmux_panes().items():
                if path == marker:
                    return pane
            time.sleep(0.1)
    # A pane passed in with `sbx exec -e TMUX_PANE ...`, for a session whose terminal isn't in tmux's reach
    return pane_hint if pane_hint in tmux_panes() else None


def within(path, directory):
    return path == directory or path.startswith(directory.rstrip("/") + "/")


def clean(value, limit=200):
    return re.sub(r"[\x00-\x1f\x7f]", "", value)[:limit] if isinstance(value, str) else ""


def notify(payload, sandbox, token, pane_hint):
    pane = pane_for(token, pane_hint)

    # The sandbox chooses cwd, so only pass it on if it's inside a workspace mounted from the Mac
    cwd = clean(payload.get("cwd"), 4096)
    workspaces = claude_sandboxes().get(sandbox, [])
    if not (any(within(cwd, w) for w in workspaces) and os.path.isdir(cwd)):
        cwd = sandbox  # not a directory here, so the label is just the sandbox's name

    event = {
        "hook_event_name": clean(payload.get("hook_event_name")),
        "tool_name": clean(payload.get("tool_name")),
        "session_id": clean(payload.get("session_id")),
        "cwd": cwd,
    }
    env = dict(os.environ)
    env.pop("TMUX_PANE", None)
    if pane:
        env["TMUX_PANE"] = pane
    try:
        subprocess.run([NOTIFY], input=json.dumps(event), text=True, env=env, cwd="/",
                       capture_output=True, timeout=15)
    except (OSError, subprocess.TimeoutExpired) as error:
        print(f"claude-notify-bridge: {NOTIFY}: {error}", file=sys.stderr)


class Handler(BaseHTTPRequestHandler):
    def do_POST(self):
        length = int(self.headers.get("Content-Length") or 0)
        sandbox = self.headers.get("X-Claude-Sandbox", "")
        if self.path != "/notify" or not 0 < length <= MAX_BODY or not SANDBOX_NAME.fullmatch(sandbox):
            self.send_error(400)
            return
        try:
            payload = json.loads(self.rfile.read(length))
            assert isinstance(payload, dict)
        except (ValueError, AssertionError):
            self.send_error(400)
            return
        token = self.headers.get("X-Claude-Token", "")
        pane_hint = self.headers.get("X-Tmux-Pane", "")
        self.send_response(204)
        self.end_headers()
        threading.Thread(
            target=notify,
            args=(payload, sandbox,
                  token if TOKEN.fullmatch(token) else None,
                  pane_hint if PANE_ID.fullmatch(pane_hint) else None),
            daemon=True,
        ).start()

    def log_message(self, *_):
        pass


# Runs inside a sandbox, with the hook script on stdin. Rewrites nothing that's already current,
# so Claude Code doesn't see a settings change on every check.
SETUP = r'''
set -e
hooks=$HOME/.claude/hooks
mkdir -p "$hooks"
cat > "$hooks/.claude-notify-sandbox.new"
if cmp -s "$hooks/.claude-notify-sandbox.new" "$hooks/claude-notify-sandbox.sh"; then
  rm "$hooks/.claude-notify-sandbox.new"
else
  mv "$hooks/.claude-notify-sandbox.new" "$hooks/claude-notify-sandbox.sh"
fi
f=$HOME/.claude/settings.json
[ -s "$f" ] || echo "{}" > "$f"
jq --arg cmd "$CMD" --arg mode "$MODE" '
  def ours: .command | tostring | contains("claude-notify-sandbox");
  .hooks |= (. // {}
    | with_entries(.value |= (. // [] | map(.hooks |= (. // [] | map(select(ours | not)))) | map(select(.hooks | length > 0))))
    | with_entries(select(.value | length > 0)))
  | if $mode == "add" then
      reduce ("Stop", "PermissionRequest") as $e (.; .hooks[$e] += [{hooks: [{type: "command", command: $cmd}]}])
    else . end
  | if .hooks == {} then del(.hooks) else . end' "$f" > "$f.claude-notify"
# cat rather than mv keeps the kit's settings.json the same file
if cmp -s "$f" "$f.claude-notify"; then rm "$f.claude-notify"; else cat "$f.claude-notify" > "$f"; rm "$f.claude-notify"; fi
[ "$MODE" = add ] || rm -f "$hooks/claude-notify-sandbox.sh"
'''


def setup_hooks(sandbox, mode):
    with open(SANDBOX_HOOK) as hook:
        script = hook.read()
    command = f"sh $HOME/.claude/hooks/claude-notify-sandbox.sh {PORT}"
    result = subprocess.run(
        ["sbx", "exec", "-i", "-e", f"CMD={command}", "-e", f"MODE={mode}", sandbox, "sh", "-c", SETUP],
        input=script, capture_output=True, text=True, timeout=60,
    )
    if result.returncode != 0:
        print(f"claude-notify-bridge: {mode} hooks in {sandbox}: {result.stderr.strip()}", file=sys.stderr)
    return result.returncode == 0


def keep_hooks_installed():
    checked = {}
    while True:
        now = time.monotonic()
        for sandbox in claude_sandboxes():
            if now - checked.get(sandbox, -RECHECK_SECONDS) >= RECHECK_SECONDS:
                try:
                    if setup_hooks(sandbox, "add"):
                        checked[sandbox] = now
                except (OSError, subprocess.TimeoutExpired) as error:
                    print(f"claude-notify-bridge: {sandbox}: {error}", file=sys.stderr)
        time.sleep(SCAN_SECONDS)


def main():
    if sys.argv[1:] == ["--remove-hooks"]:
        for sandbox in claude_sandboxes():
            print(f"{sandbox}: {'removed' if setup_hooks(sandbox, 'remove') else 'failed'}")
        return
    threading.Thread(target=keep_hooks_installed, daemon=True).start()
    # Loopback only: the sandbox proxy delivers host.docker.internal requests to the Mac's localhost
    ThreadingHTTPServer(("127.0.0.1", PORT), Handler).serve_forever()


if __name__ == "__main__":
    main()
