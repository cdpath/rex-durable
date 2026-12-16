# rex-durable

Automatic agent session & layout persistence for [Rex](https://www.superlogical.com/rex), built around Rex's native Lua, event, action, layout, and `OSC 7501` protocols.

Rex saves your sessions, windows (tabs), and splits when its server stops, and restores them when it starts again—but every pane returns as a fresh shell. `rex-durable` watches your workspace in real time and automatically resumes your coding agents on their exact conversations:

| Running in the pane | After a Rex server restart / reboot |
| --- | --- |
| **Antigravity CLI (`agy`)** | Resumes exact conversation: `agy --conversation <id>` |
| **Pi coding agent (`pi`)** | Resumes exact conversation: `pi --session <id>` (+ native `OSC 7501` tab status!) |
| **Factory Droid (`droid`)** | Resumes exact conversation: `droid --resume <id>` |
| **Cursor Agent (`cursor-agent` / `agent`)** | Resumes exact conversation: `cursor-agent --resume <id>` or `agent --resume <id>` |
| **Amp (`amp`)** | Resumes exact thread: `amp threads continue <id>` |
| **Devin CLI (`devin`)** | Resumes exact session: `devin --resume <id>` |
| **Claude Code (`claude`)** | Resumes exact conversation: `claude --resume <id>` |
| **Codex (`codex`)** | Resumes exact conversation: `codex resume <id>` |
| **[fx](https://fx.sh) (`fx`)** | Resumes exact conversation: `fx --resume <id>` |
| Any other program | Staged at the shell prompt without executing (press Enter to run) |
| Plain shell | Left untouched |

Chats preserve their CLI options (`--model`, `--effort`, `--thinking`, `--mode`, `--sandbox`, `--dangerously-skip-permissions`, etc.) and come back in the exact same tab, split, working directory, custom block label, focus, and zoom state.

### Codex tabs in the same directory

When several Codex terminals share an app server, the server holds their rollout files. For tabs without a known thread ID, rex-durable matches the terminal title owned by the foreground Codex process against the names in `~/.codex/session_index.jsonl` and the server's open main threads in that directory. The default title combines the thread name and the last component of the working directory. For example, `fix auth | myrepo` can identify a chat in `/work/myrepo`. The full working directory must also match the rollout metadata. Until the title matches a unique thread, the command stays staged. Custom or truncated titles can prevent a match.

Before restarting, check `rex do durable_status --json`. If a snapshot summary shows `unresolved codex`, those panes have no saved thread ID. Rex will stage their commands without running them. Give same-named chats distinct names with `/rename`, wait for their titles to update, and check `rex do durable_save --json` again.

## Rex Best Practices Architecture

Unlike polling/shell-heavy approaches, `rex-durable` is designed specifically around Rex's native APIs:

- **Real-time `terminal.process_changed` event stream**: Runs a single in-process `rex do --all` watcher subscribing to `terminal.process_changed`, `terminal.program_status_changed`, `session_view_changed`, and lifecycle events with bounded trailing burst debouncing (`pending:cancel()` + `rex.after`)—no periodic child `rex` process spawning.
- **Zero `client_connected` noise (`session.attach_all`)**: Uses `session.attach_all` instead of per-session `session.attach`, so `rex-durable` never pollutes `session.list_clients` or emits spurious client join/leave events.
- **Native `com.superlogical.terminal.process` & `modes` inspection**: Uses Rex's kernel-resolved `script`, `invoked_path`, and `argv0` fields to identify Node/Bun agent wrappers, skips remote `host_id` blocks, and checks `com.superlogical.terminal.modes` (`screen ~= "alternate"`) before typing into any pane.
- **Full layout fidelity via `rex.layout.*`**: Rebuilds splits with `rex.layout.horizontal` / `rex.layout.vertical` / `rex.layout.block`, preserving window focus (`w.focused_block_id`), zoomed panes (`w.zoomed_block_id`), and custom block labels (`b.label`).
- **First-class `rex.action` commands**: Registers typed actions (`durable_status`, `durable_save`, `durable_reopen`, `durable_repair`, `durable_undo_close`, `durable_checkpoint`, `durable_rebuild`) with `args` validation schemas—callable from the Command Palette, keybindings (`rex.bind`), or directly via `rex do <action> [--json]`.
- **Native `OSC 7501` Program Status for Pi**: Since Rex doesn't yet ship a built-in hook for Pi, `extensions/rex-durable.ts` both tracks `REX_BLOCK` $\rightarrow$ `sessionId` + `process.argv` and emits spec-compliant `OSC 7501` (`app=pi`: `idle`, `working`, `blocked`, `done`) so Pi gets native Rex tab spinners and session-picker badges.
- **`SessionStart` hook for Claude Code, Droid, and Cursor Agent**: `install.sh` registers `hooks/rex-durable-hook.sh` in `~/.claude/settings.json`, `~/.factory/settings.json`, and `~/.cursor/hooks.json` (`sessionStart`). Inside a Rex pane the hook records which session each block runs, so two agents in one folder resume on their own sessions. Outside Rex it does nothing, and it ignores subagent sessions. Pass `--no-hooks` to skip it. `uninstall.sh` removes it. Without the hook, `rex-durable` detects open Cursor Agent `store.db` files or falls back to the newest main session file in the folder (`~/.cursor/chats/<md5(cwd)>/` for Cursor Agent), and only when a single tab runs that agent there. Two tabs without open files or hooks in one folder are then saved as plain programs with no session to resume.

## Install

```sh
git clone https://github.com/cdpath/rex-durable ~/Developer/rex-durable
cd ~/Developer/rex-durable
./install.sh --add-to-config
```

## Usage

Day to day, everything is automatic. Whenever you want to inspect or control snapshots manually, use the first-class Rex actions from any terminal (or press `Cmd+Shift+P` and search **"Durable"**):

```sh
rex do durable_status                         # inspect snapshots, checkpoints & last restore (JSON)
rex do durable_save                           # snapshot immediately
rex do durable_checkpoint name=before-update  # pin a named checkpoint
rex do durable_reopen dry_run=true            # preview what reopen would type
rex do durable_reopen                         # resume saved chats in idle tabs
rex do durable_repair dry_run=true            # preview missing tabs after a mass close
rex do durable_repair                         # recreate closed tabs/sessions & resume chats
rex do durable_undo_close dry_run=true        # preview the most recently closed tab/session
rex do durable_undo_close                     # reopen the last closed tab/session & resume its agent
rex do durable_rebuild from=before-update yes=true
```

You can also bind keys in `~/.config/rex/init.lua`:

```lua
require("rex_durable")
rex.bind("cmd+z", "durable_undo_close")       -- or "cmd+shift+t" / "ctrl+b>u"
rex.bind("ctrl+b>ctrl+s", "durable_checkpoint")
rex.bind("ctrl+b>ctrl+r", "durable_repair")
```

After editing `~/.config/rex/init.lua`, run `rex config reload` to apply the keybindings.

## Development & Tests

```sh
test/e2e.sh          # unit tests + isolated e2e suite on a throwaway Rex server
test/e2e.sh --unit   # unit tests only
```

## Uninstall

```sh
./uninstall.sh          # stop service & remove installed scripts/extensions/skills (keeps snapshots)
./uninstall.sh --purge  # also delete saved snapshots
```

## Credits & License

Inspired by Herdr's automatic agent session resumption and [fazxes/rex-durable](https://github.com/fazxes/rex-durable). Released under the [MIT License](LICENSE).
