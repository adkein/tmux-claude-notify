# tmux-claude-notify

macOS desktop notifications for [Claude Code](https://claude.com/claude-code) sessions running in tmux. They tell you **which** session needs you, and take you to its pane when you click.

When a session finishes responding or is waiting for a permission, you get a notification like:

> **Claude Code**
> api · my-project (fix-login-bug)
> Fix login redirect loop: Finished responding

- **Subtitle:** the tmux window, the project folder, and the git branch.
- **Message:** the session's title (the one Claude Code shows, or that you set with `/rename`), then what happened: *Finished responding* or *Needs permission: Bash*.
- **Click:** brings your terminal to the front and switches tmux to the session's window and pane.
- **No pile-up:** each session keeps one notification. A newer one replaces the older.
- **Quiet when you're watching:** if your terminal is the frontmost app and the session's pane is on screen, you only hear the sound, and any earlier notification from that session is cleared.
- **Sounds:** one for "finished" and another for "needs permission", configurable.

**Not using tmux?** The hook still runs, but you only get the folder and branch, and a click brings the terminal app forward rather than the session's window or tab. Claude Code's built-in notifications are likely a better fit: set `preferredNotifChannel` in your Claude Code settings (for example to iTerm2, Kitty or Ghostty), so the notification comes from your terminal itself.

This is a Claude Code hook, not a tmux plugin, so it installs with `./install.sh` rather than TPM.

To see all your sessions at once, not just the one that needs you, try the companion [tmux-claude-sessions](https://github.com/adkein/tmux-claude-sessions): a tmux popup listing every running session with its state, and a keypress to jump to one.

## Requirements

- macOS
- [Homebrew](https://brew.sh) packages:
  ```sh
  brew install jq terminal-notifier
  ```
- [tmux](https://github.com/tmux/tmux), for the window name, the session title, click-to-focus, and staying quiet when you're watching

## Install

```sh
git clone https://github.com/adkein/tmux-claude-notify.git
cd tmux-claude-notify
./install.sh
```

The installer:
1. copies `claude-notify.sh` to `~/.claude/hooks/`,
2. adds it to the `Stop` and `PermissionRequest` hooks in `~/.claude/settings.json`, keeping any hooks you already have and backing the file up first,
3. sends a test notification.

It's safe to re-run. Claude Code picks up settings changes without a restart.

The first time, macOS may hold notifications back until you allow them for **terminal-notifier** in **System Settings → Notifications**. Banners or alerts both work. Pick **Alerts** if you want them to stay until you click.

If you already have a hook that plays a sound on `Stop` (e.g. `afplay ...`), remove it, or you'll hear both.

### Manual install

Copy the script:

```sh
mkdir -p ~/.claude/hooks
install -m 755 claude-notify.sh ~/.claude/hooks/claude-notify.sh
```

Then add the hooks to `~/.claude/settings.json`, merging with any `hooks` you already have:

```json
{
  "hooks": {
    "Stop": [
      { "hooks": [{ "type": "command", "command": "~/.claude/hooks/claude-notify.sh" }] }
    ],
    "PermissionRequest": [
      { "hooks": [{ "type": "command", "command": "~/.claude/hooks/claude-notify.sh" }] }
    ]
  }
}
```

## Docker sandboxes

If you run Claude Code in [Docker Sandboxes](https://docs.docker.com/ai/sandboxes/) (`sbx run claude`, or `sbx exec -it <sandbox> claude`), hooks run inside the sandbox's Linux VM. There's no `terminal-notifier` or tmux in there. Install the bridge instead:

```sh
./install.sh --sbx
```

You get the same notifications, click-to-focus included, however many sessions share a sandbox. The installer:
1. copies `claude-notify.sh`, `claude-notify-bridge.py` and `claude-notify-sandbox.sh` to `~/.claude/hooks/`,
2. starts the bridge as a LaunchAgent (`io.github.adkein.claude-notify-bridge`), listening on `127.0.0.1:7381`,
3. adds a sandbox network policy rule that lets sandboxes POST to the bridge, and nothing else: `sbx policy allow network localhost:7381 --method POST --path /notify`,
4. sends a test notification through the bridge.

The bridge keeps the hook installed in every running `claude` sandbox, existing and new. Every 15 seconds it checks for sandboxes it hasn't set up yet, and re-checks each one every 10 minutes. For each, it copies `claude-notify-sandbox.sh` into the sandbox's `~/.claude/hooks/` and adds it to the `Stop` and `PermissionRequest` hooks in the sandbox's `~/.claude/settings.json`, next to the kit's own hooks. Your Mac's `~/.claude/settings.json` is left alone. Use both modes if you run Claude Code both ways.

How the bridge finds the pane: the hook writes an invisible OSC 7 escape sequence (a terminal's "current directory" report), carrying a one-off random token, to its session's terminal. `sbx` carries it to the tmux pane showing the session, and tmux stores it as that pane's `#{pane_path}`. The hook POSTs the event with the token, and the bridge looks for the pane holding it. The workspace is mounted at the same path as on your Mac, so the folder and branch still work. A `cwd` from outside the mounted workspace is replaced by the sandbox's name, so the bridge never runs git in a directory the sandbox picked.

Notes:
- Sandboxes run Claude with `--dangerously-skip-permissions`, so you'll mostly see *Finished responding*.
- A pane's `#{pane_path}` keeps the last token until something else sets it. tmux's usual "same directory" setting, `#{pane_current_path}`, is a different value and isn't affected.
- Not in tmux? The token goes to your terminal app, which may record it as the session's current directory. You still get notifications, but without click-to-focus.
- If a session's terminal can't carry the token, pass the pane in instead: `sbx exec -it -e TMUX_PANE <sandbox> claude`.
- Set `CLAUDE_NOTIFY_BRIDGE_PORT` before installing to use another port. The bridge's errors go to `~/Library/Logs/claude-notify-bridge.log`.

## Configuration

Set these environment variables in the `env` block of `~/.claude/settings.json`. Hooks inherit Claude Code's environment.

| Variable | Default | Purpose |
|---|---|---|
| `CLAUDE_NOTIFY_STOP_SOUND` | `Basso` | Sound when a session finishes responding |
| `CLAUDE_NOTIFY_PERMISSION_SOUND` | `Morse` | Sound when a session waits for permission |
| `CLAUDE_NOTIFY_TERMINAL_APP` | the app that launched Claude Code | Bundle id of the app a click brings forward, e.g. `com.googlecode.iterm2` |

Sound names are the files in `/System/Library/Sounds` without the extension: Basso, Blow, Bottle, Frog, Funk, Glass, Hero, Morse, Ping, Pop, Purr, Sosumi, Submarine, Tink.

```json
{
  "env": {
    "CLAUDE_NOTIFY_STOP_SOUND": "Glass"
  }
}
```

### tmux tips

- **Name your windows** (`prefix ,` or `tmux rename-window api`). A window tmux named on its own is named after the `claude` binary, which is just a version number. For those the notification shows `session:index` (e.g. `work:3`) instead.
- **The session title** comes from the pane title, which Claude Code sets. tmux lets programs set it by default (`allow-set-title on`). If titles are missing, check you haven't turned that off.

## Test it

Pipe a sample hook payload into the script:

```sh
echo '{"hook_event_name":"Stop","cwd":"'"$PWD"'","session_id":"test"}' | ~/.claude/hooks/claude-notify.sh
echo '{"hook_event_name":"PermissionRequest","tool_name":"Bash","cwd":"'"$PWD"'","session_id":"test"}' | ~/.claude/hooks/claude-notify.sh
```

Run it inside tmux to see the window and title. Switch to another window before clicking, to see click-to-focus.

## How it works

Claude Code runs the hook with a JSON payload on stdin (`cwd`, `session_id`, `hook_event_name`, and for permissions `tool_name`). The script:

- takes the folder and branch from `cwd`,
- asks tmux, through the `TMUX_PANE` variable the hook inherits, for the window name and the pane title,
- calls `terminal-notifier` with `-activate <terminal app>` and, inside tmux, `-execute "tmux switch-client -t %N \; select-window -t %N \; select-pane -t %N"`. The pane id (`%N`) stays valid when windows are renamed or renumbered.

## Limitations

- macOS only.
- With several tmux clients attached, a click switches the one used most recently.
- "Pane on screen" is what tmux knows. If the tmux client runs in a terminal tab or window that's behind another, the hook still treats the pane as visible and only plays the sound.
- A click brings forward the terminal *app*. If you have several windows of it, macOS decides which comes to the front.

## Uninstall

Remove the two `claude-notify.sh` entries from the `hooks` in `~/.claude/settings.json`, then:

```sh
rm ~/.claude/hooks/claude-notify.sh
```

For the Docker Sandboxes bridge, stop it first, or it puts the hooks back. Then remove the hooks from every running sandbox, and the files:

```sh
launchctl bootout gui/$(id -u)/io.github.adkein.claude-notify-bridge
python3 ~/.claude/hooks/claude-notify-bridge.py --remove-hooks
rm ~/Library/LaunchAgents/io.github.adkein.claude-notify-bridge.plist \
   ~/.claude/hooks/claude-notify-bridge.py ~/.claude/hooks/claude-notify-sandbox.sh
```

Finally, remove the network rule: find its id in `sbx policy inspect local-policy` (the `localhost:7381` POST `/notify` row), then run `sbx policy rm network --id <id>`.

## License

[MIT](LICENSE)
