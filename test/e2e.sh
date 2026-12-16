#!/bin/bash
# End-to-end test of rex-durable on a throwaway Rex server.
#
#   test/e2e.sh                 (needs Rex installed and a C compiler)
#   test/e2e.sh --unit          only the unit tests
#   REX=/path/to/rex test/e2e.sh
#
# It runs its own Rex server on its own socket and state folder, with fake
# fx, Claude Code, Codex, Pi, and agy chats that keep their files in a throwaway
# home folder. It never connects to your own Rex server or touches your real
# chats, and it stops only the server it started, by its process ID.
set -euo pipefail

here=$(cd "$(dirname "$0")/.." && pwd)
os=$(uname -s)
if [ -z "${REX:-}" ]; then
  current="$HOME/Library/Application Support/com.superlogical.rex/RexServer/Versions/Current/Rex Server.app/Contents/MacOS/rex"
  if [ "$os" = Darwin ] && [ -x "$current" ]; then REX=$current; else REX=$(command -v rex); fi
fi

T=$(cd "$(mktemp -d /tmp/rex-durable-e2e.XXXXXX)" && pwd -P)
H=$T/home
mkdir -p "$H" "$T/bin" "$T/other" "$T/share/cursor-agent/versions/2026.05" "$T/state" "$T/durable" "$T/config" "$T/my proj"
: >"$T/config/init.lua"
SOCK="unix://$T/rex.sock"
passed=0
failed=0

clean_env() {
  env -u REX_SESSION -u REX_BLOCK -u REX_SERVER -u REX_CLIENT -u REX_CONFIG \
      -u PI_CODING_AGENT_DIR -u PI_CODING_AGENT_SESSION_DIR -u REX_DURABLE_STATE_DIR \
      -u XDG_CACHE_HOME -u XDG_DATA_HOME "$@"
}
R() { clean_env "$REX" --autostart=false -S "$SOCK" "$@"; }
D() { HOME="$H" R do "$here/durable.lua" "state_dir=$T/durable" notify=false "$@"; }
show() { HOME="$H" R do "$here/test/e2e_show.lua" "state_dir=$T/durable"; }

server_pid=""
watch_pid=""
daemon_pid=""
start_server() {
  env -u REX_SESSION -u REX_BLOCK -u REX_SERVER -u REX_CLIENT -u REX_CONFIG \
      -u PI_CODING_AGENT_DIR -u PI_CODING_AGENT_SESSION_DIR \
      -u XDG_CACHE_HOME -u XDG_DATA_HOME \
      HOME="$H" REX_DURABLE_STATE_DIR="$T/durable" \
    "$REX" server run --listen "$SOCK" --state-dir "$T/state" --config "$T/config/init.lua" "$@" \
    >>"$T/server.log" 2>&1 &
  server_pid=$!
  for _ in $(seq 1 50); do
    if R ls >/dev/null 2>&1; then return 0; fi
    sleep 0.2
  done
  echo "the test server didn't start:"; cat "$T/server.log"; exit 1
}
stop_server() {
  if [ -n "$server_pid" ]; then
    kill -TERM "$server_pid" 2>/dev/null || true
    for _ in $(seq 1 50); do
      kill -0 "$server_pid" 2>/dev/null || break
      sleep 0.2
    done
    if kill -0 "$server_pid" 2>/dev/null; then
      echo "the test server didn't stop; killing it"
      kill -KILL "$server_pid" 2>/dev/null || true
      failed=$((failed + 1))
    fi
    wait "$server_pid" 2>/dev/null || true
    server_pid=""
  fi
  sleep 1
}
stop_watcher() {
  rm -f "$T/supervise"
  if [ -f "$T/watch.pid" ]; then kill "$(cat "$T/watch.pid")" 2>/dev/null || true; fi
  if [ -n "$watch_pid" ]; then kill "$watch_pid" 2>/dev/null || true; wait "$watch_pid" 2>/dev/null || true; fi
  watch_pid=""
}
cleanup() {
  if [ -n "$daemon_pid" ]; then kill "$daemon_pid" 2>/dev/null || true; fi
  stop_watcher
  stop_server
  for p in $(pgrep -f "^$T/(bin|other|share)/" || true); do kill "$p" 2>/dev/null || true; done
  if [ "$failed" -gt 0 ] || [ "${KEEP:-0}" = 1 ]; then
    echo "Kept the test folder for a look: $T"
  else
    rm -rf "$T"
  fi
}
trap cleanup EXIT

ok() { passed=$((passed + 1)); echo "  ok    $1"; }
bad() { failed=$((failed + 1)); echo "  FAIL  $1"; }
expect() {
  local what=$1; shift
  if "$@"; then ok "$what"; else bad "$what"; fi
}
running() { pgrep -f -x "$1" | wc -l | tr -d ' '; }
has_line() { printf '%s\n' "$listing" | grep -E -q -- "$1"; }
lacks_line() { ! has_line "$1"; }
block() { printf '%s\n' "$1" | awk -v s="$2" -v tab="$3" '$1 == s && $2 == tab { print $NF }'; }

for app in fx claude codex pi agy droid cursor-agent amp devin; do
  cc -O0 -o "$T/bin/$app" -DAPP="\"$app\"" -DFAKE_HOME="\"$H\"" "$here/test/fake.c"
done
cp "$T/bin/cursor-agent" "$T/share/cursor-agent/versions/2026.05/node"
: >"$T/share/cursor-agent/versions/2026.05/index.js"
cat >"$T/bin/agent" <<EOF
#!/bin/bash
exec -a "\$0" "$T/share/cursor-agent/versions/2026.05/node" --use-system-ca "$T/share/cursor-agent/versions/2026.05/index.js" "\$@"
EOF
chmod +x "$T/bin/agent"
cat >"$T/other_agent.c" <<'EOF'
#include <unistd.h>
int main(void) { for (;;) pause(); }
EOF
cc -O0 -o "$T/other/agent" "$T/other_agent.c"
CODEX_ID=11111111-2222-4333-8444-555555555555
AGY_ID=22222222-3333-4444-8555-666666666666

echo "0. Unit tests"
start_server
if (cd / && R do "$here/test/unit.lua" "root=$here") >"$T/unit.log" 2>&1; then ok "$(tail -1 "$T/unit.log")"; else cat "$T/unit.log"; bad "unit tests"; fi
if "$here/test/hook.sh" >"$T/hook.log" 2>&1; then ok "SessionStart hook: $(tail -1 "$T/hook.log")"; else cat "$T/hook.log"; bad "SessionStart hook tests"; fi
if [ "${1:-}" = "--unit" ]; then echo; echo "$passed passed, $failed failed"; [ "$failed" = 0 ]; exit; fi

echo "0a. Match wrapped Codex panes to the shared daemon's rollout by title"
mkdir -p "$T/wrapped" "$H/.codex/app-server-daemon" "$H/.codex/sessions"
cp "$T/bin/codex" "$T/bin/node"
R new wrapped -c "$T/wrapped" --shell=none -- "$T/bin/node" "$T/bin/codex" --no-rollout >/dev/null
rollout="$H/.codex/sessions/rollout-shared-$CODEX_ID.jsonl"
printf '{"type":"session_meta","payload":{"originator":"codex-tui","id":"%s","cwd":"%s"}}\n' \
  "$CODEX_ID" "$T/wrapped" >"$rollout"
printf '{"id":"%s","thread_name":"Fix auth"}\n' "$CODEX_ID" >"$H/.codex/session_index.jsonl"
bash -c 'exec 3<"$1"; exec -a "codex app-server" sleep 600' _ "$rollout" &
daemon_pid=$!
printf '{"pid":%s}\n' "$daemon_pid" >"$H/.codex/app-server-daemon/daemon.pid"
sleep 1
D mode=save
listing=$(show)
expect "wrapped Codex without a title stays staged" has_line '^wrapped 1\.1 program - .*/node .*/codex --no-rollout '

R new titled -c "$T/wrapped" --shell=none --env 'FAKE_CODEX_TITLE=Fix auth | wrapped' \
  -- "$T/bin/node" "$T/bin/codex" --no-rollout >/dev/null
sleep 1
D mode=save
listing=$(show)
expect "titled wrapped Codex resolves the daemon's rollout" has_line "^titled 1\.1 chat codex $CODEX_ID "
expect "untitled pane stays staged alongside the matching pane" has_line '^wrapped 1\.1 program - '
R kill wrapped titled >/dev/null
kill "$daemon_pid" 2>/dev/null || true; wait "$daemon_pid" 2>/dev/null || true; daemon_pid=""
rm -f "$H/.codex/app-server-daemon/daemon.pid" "$H/.codex/session_index.jsonl" "$rollout"

echo "1. Save what runs in each tab (including custom labels, focus & zoom)"
R do "$here/test/e2e_setup.lua" "bin=$T/bin" "dir=$T/my proj" "other=$T/other" >/dev/null
sleep 3
D mode=save
listing=$(show)
# Label & zoom the agy split pane to test layout fidelity across rebuild & repair
AGY_BLK=$(block "$listing" work 6.2)
R do -s work -e "
  rex.session.set_block_label{ block_id = '$AGY_BLK', label = 'agy-agent' }
  rex.session.focus_block{ block_id = '$AGY_BLK' }
  rex.session.zoom_block{ block_id = '$AGY_BLK', zoom = true }
  return 'ok'
" >/dev/null
D mode=save
listing=$(show)
expect "fx chat and its conversation" has_line '^work 1\.1 chat fx FXA '
expect "codex chat from its open rollout file" has_line "^work 1\.2 chat codex $CODEX_ID "
expect "new claude chat from its newest session file" has_line '^work 2\.1 chat claude 00000000-0000-4000-8000-'
expect "another program and its command" has_line '^work 3\.1 program - sleep 4242 '
expect "a plain shell" has_line '^work 4\.1 shell '
expect "new pi chat from its newest session file" has_line '^work 6\.1 chat pi 00000000-0000-4000-8000-'
expect "agy chat from its open brain directory" has_line "^work 6\.2 chat agy $AGY_ID "
expect "droid interactive resume resolved from ~/.factory/sessions" has_line '^work 7\.1 chat droid 00000000-0000-4000-8000-'
expect "cursor-agent chat from its open store.db" has_line '^work 8\.1 chat cursor-agent 00000000-0000-4000-8000-'
expect "agent wrapper detected as cursor-agent chat" has_line '^work 8\.2 chat cursor-agent 00000000-0000-4000-8000-'
expect "amp chat from its open thread log" has_line '^work 9\.1 chat amp T-00000000-0000-4000-8000-'
expect "devin chat from its child acp process lock file" has_line '^work 9\.2 chat devin fake-devin-'
expect "unrelated agent binary saved as program" has_line "^work 10\.1 program - .*agent --port 8080 "
expect "snapshot strips --api-key secret from cursor-agent argv" sh -c "! grep -q 'secret123' '$T/durable/snapshots'/*.json"
expect "a second session" has_line '^side 1\.1 chat fx FXB '
WORK_SID=$(R ls --json | tr ',' '\n' | awk -F'"' '/session_id/{print $4; exit}')
expect "durable save leaves zero attached session clients" \
  test "$(R do --all -e "return #((rex.session.list_clients{ session_id = '$WORK_SID' } or {}).clients or {})")" = 0
before=$listing
CLAUDE_ID=$(printf '%s\n' "$listing" | awk '$1 == "work" && $2 == "2.1" { print $5 }')
PI_ID=$(printf '%s\n' "$listing" | awk '$1 == "work" && $2 == "6.1" { print $5 }')
DROID_ID=$(printf '%s\n' "$listing" | awk '$1 == "work" && $2 == "7.1" { print $5 }')
CURSOR_ID=$(printf '%s\n' "$listing" | awk '$1 == "work" && $2 == "8.1" { print $5 }')
AGENT_ID=$(printf '%s\n' "$listing" | awk '$1 == "work" && $2 == "8.2" { print $5 }')
AMP_ID=$(printf '%s\n' "$listing" | awk '$1 == "work" && $2 == "9.1" { print $5 }')
DEVIN_ID=$(printf '%s\n' "$listing" | awk '$1 == "work" && $2 == "9.2" { print $5 }')

echo "2. Restart: Rex brings back the tabs, rex-durable the programs"
stop_server
expect "the fake chats stopped with the server" test "$(running "$T/bin/fx --resume FXA")" = 0
start_server
(cd "$T" && exec "$T/bin/fx" --resume FXC >/dev/null) &
outside_pid=$!
sleep 1
R do -s side -e "rex.block.call('com.superlogical.terminal', 'write', \
  { block_id = '$(block "$before" side 1.1)', data = 'sleep 8\\n' }) return 'ok'" >/dev/null
for _ in $(seq 1 40); do
  [ "$(running "sleep 8")" = 1 ] && break
  sleep 0.25
done
D mode=startup >"$T/startup.log"
sleep 3
D mode=save
listing=$(show)
expect "fx chat reopened in the same tab" has_line "^work 1\.1 chat fx FXA $(block "$before" work 1.1)\$"
expect "codex chat reopened on its conversation" has_line "^work 1\.2 chat codex $CODEX_ID "
expect "claude chat reopened on its conversation" has_line "^work 2\.1 chat claude $CLAUDE_ID "
expect "pi chat reopened on its conversation with kept flags" \
  test "$(running "$T/bin/pi --model zhipu/glm-5.3 --thinking max --session $PI_ID")" = 1
expect "pi chat saved in the same split pane" has_line "^work 6\.1 chat pi $PI_ID "
expect "agy chat reopened on its conversation with kept flags" \
  test "$(running "$T/bin/agy --effort high --conversation $AGY_ID")" = 1
expect "agy chat saved in the same split pane" has_line "^work 6\.2 chat agy $AGY_ID "
expect "droid chat reopened with --resume and kept --auto flag" \
  test "$(running "$T/bin/droid --auto high --resume $DROID_ID")" = 1
expect "droid chat saved in its tab" has_line "^work 7\.1 chat droid $DROID_ID "
expect "cursor-agent chat reopened with kept --model flag" \
  test "$(running "$T/bin/cursor-agent --model opus --resume $CURSOR_ID")" = 1
expect "cursor-agent chat saved in its split pane" has_line "^work 8\.1 chat cursor-agent $CURSOR_ID "
expect "agent wrapper reopened via agent alias with kept --yolo flag" \
  test "$(running "$T/bin/agent --use-system-ca $T/share/cursor-agent/versions/2026.05/index.js --yolo --resume $AGENT_ID")" = 1
expect "agent wrapper chat saved in its split pane" has_line "^work 8\.2 chat cursor-agent $AGENT_ID "
expect "amp chat reopened on its thread with kept flags" \
  test "$(running "$T/bin/amp --model opus --fast threads continue $AMP_ID")" = 1
expect "amp chat saved in its split pane" has_line "^work 9\.1 chat amp $AMP_ID "
expect "devin chat reopened with --resume and kept flags" \
  test "$(running "$T/bin/devin --model claude-opus-4 --sandbox --resume $DEVIN_ID")" = 1
expect "devin chat saved in its split pane" has_line "^work 9\.2 chat devin $DEVIN_ID "
expect "unrelated agent binary typed, not run" test "$(running "$T/other/agent --port 8080")" = 0
expect "a busy tab was waited for" grep -q 'trying again' "$T/startup.log"
expect "second session's chat reopened once its tab was free" has_line '^side 1\.1 chat fx FXB '
expect "program typed, not run" test "$(running "sleep 4242")" = 0
expect "program's command is waiting at the prompt" \
  sh -c "'$REX' --autostart=false -S '$SOCK' capture --trim -s work -b '$(block "$before" work 3.1)' | tail -1 | grep -q 'sleep 4242'"
expect "chat already open elsewhere left alone" grep -q 'fx chat FXC is already open' "$T/startup.log"
expect "one copy of each chat" test "$(running "$T/bin/fx --resume FXA")" = 1
expect "the outside copy is the only FXC" test "$(running "$T/bin/fx --resume FXC")" = 1

echo "3. Run again on the same server: nothing is opened twice"
D mode=startup >"$T/startup2.log"
sleep 2
expect "no second copy of fx" test "$(running "$T/bin/fx --resume FXA")" = 1
expect "no second claude" test "$(running "$T/bin/claude --resume $CLAUDE_ID")" = 1
expect "no second pi" test "$(running "$T/bin/pi --model zhipu/glm-5.3 --thinking max --session $PI_ID")" = 1
expect "no second agy" test "$(running "$T/bin/agy --effort high --conversation $AGY_ID")" = 1
expect "no second cursor-agent" test "$(running "$T/bin/cursor-agent --model opus --resume $CURSOR_ID")" = 1
expect "no second amp" test "$(running "$T/bin/amp --model opus --fast threads continue $AMP_ID")" = 1
expect "no second devin" test "$(running "$T/bin/devin --model claude-opus-4 --sandbox --resume $DEVIN_ID")" = 1
expect "nothing typed the second time" sh -c "! grep -q ' type ' '$T/startup2.log'"

echo "4. Empty server: rex-durable rebuilds sessions with rex.layout.*, labels, focus & zoom"
stop_server
start_server --restore=false
expect "the new server starts with no sessions" \
  test "$(R do -e 'return #((rex.call("session.list") or {}).sessions or {})')" = 0
D mode=startup >"$T/startup3.log"
sleep 3
D mode=save
listing=$(show)
expect "work session rebuilt with its fx chat" has_line '^work 1\.1 chat fx FXA '
expect "codex split rebuilt" has_line "^work 1\.2 chat codex $CODEX_ID "
expect "pi split rebuilt" has_line "^work 6\.1 chat pi $PI_ID "
expect "agy split rebuilt" has_line "^work 6\.2 chat agy $AGY_ID "
expect "cursor-agent split rebuilt" has_line "^work 8\.1 chat cursor-agent $CURSOR_ID "
expect "agent wrapper split rebuilt" has_line "^work 8\.2 chat cursor-agent $AGENT_ID "
expect "amp split rebuilt" has_line "^work 9\.1 chat amp $AMP_ID "
expect "devin split rebuilt" has_line "^work 9\.2 chat devin $DEVIN_ID "
NEW_AGY_BLK=$(block "$listing" work 6.2)
expect "custom block label preserved on rebuild" \
  test "$(R do -s work -e "return rex.session.describe_block{ block_id = '$NEW_AGY_BLK' }.block.label")" = '"agy-agent"'
expect "zoomed pane state preserved on rebuild" \
  test "$(R do -s work -e 'return rex.session.view{}.windows[6].zoomed_block_id')" = "\"$NEW_AGY_BLK\""
expect "focused pane preserved on rebuild" \
  test "$(R do -s work -e 'return rex.session.view{}.windows[6].focused_block_id')" = "\"$NEW_AGY_BLK\""
expect "side session rebuilt" has_line '^side 1\.1 chat fx FXB '
expect "still only the outside FXC" test "$(running "$T/bin/fx --resume FXC")" = 1
kill "$outside_pid" 2>/dev/null || true

echo "5. In-process event watcher reacts to terminal.process_changed & server restarts"
touch "$T/supervise"
(
  while [ -e "$T/supervise" ]; do
    env -u REX_SESSION -u REX_BLOCK -u REX_SERVER -u REX_CLIENT -u REX_CONFIG \
        -u PI_CODING_AGENT_DIR -u PI_CODING_AGENT_SESSION_DIR -u REX_DURABLE_STATE_DIR \
        -u XDG_CACHE_HOME -u XDG_DATA_HOME HOME="$H" \
      "$REX" --autostart=false -S "$SOCK" do "$here/durable.lua" --all mode=watch \
      "state_dir=$T/durable" notify=false >>"$T/watch.log" 2>&1 &
    echo $! >"$T/watch.pid"
    wait $! || true
    sleep 1
  done
) &
watch_pid=$!
sleep 3
expect "in-process watcher started" grep -q 'watching' "$T/watch.log"
# Start a chat inside the plain shell tab (work 4.1) and verify terminal.process_changed
# triggers an automatic in-process save within ~4s without waiting for the 30s poll!
SHELL_BLK=$(block "$listing" work 4.1)
R do -s work -e "rex.block.call('com.superlogical.terminal', 'write', \
  { block_id = '$SHELL_BLK', data = \"'$T/bin/fx' --resume FX_LIVE\\n\" }) return 'ok'" >/dev/null
for _ in $(seq 1 16); do
  show | grep -q '^work 4\.1 chat fx FX_LIVE ' && break
  sleep 0.5
done
expect "terminal.process_changed saved newly started chat in real time" \
  sh -c "'$REX' --autostart=false -S '$SOCK' do '$here/test/e2e_show.lua' 'state_dir=$T/durable' | grep -q '^work 4\.1 chat fx FX_LIVE '"
stop_server
start_server
for _ in $(seq 1 40); do
  grep -q 'reopened [1-9]' "$T/watch.log" && break
  sleep 0.5
done
expect "watcher reopened the chats after the restart" grep -q 'reopened [1-9]' "$T/watch.log"
sleep 2
D mode=save
listing=$(show)
expect "fx chat back in its tab" has_line '^work 1\.1 chat fx FXA '
expect "codex chat back in its split" has_line "^work 1\.2 chat codex $CODEX_ID "
expect "claude chat back" has_line "^work 2\.1 chat claude $CLAUDE_ID "
expect "real-time FX_LIVE chat also reopened" has_line '^work 4\.1 chat fx FX_LIVE '
expect "pi chat back" has_line "^work 6\.1 chat pi $PI_ID "
expect "agy chat back" has_line "^work 6\.2 chat agy $AGY_ID "
expect "cursor-agent chat back" has_line "^work 8\.1 chat cursor-agent $CURSOR_ID "
expect "agent wrapper chat back" has_line "^work 8\.2 chat cursor-agent $AGENT_ID "
expect "amp chat back" has_line "^work 9\.1 chat amp $AMP_ID "
expect "devin chat back" has_line "^work 9\.2 chat devin $DEVIN_ID "
expect "side session's chat back" has_line '^side 1\.1 chat fx FXB '
expect "one copy of each chat" test "$(running "$T/bin/fx --resume FXA")" = 1
rm -f "$T/supervise"
stop_watcher

echo "6. First-class rex.action commands load, validate args, and return structured JSON"
sed -e "s|@REX@|$REX|" -e "s|@SCRIPT@|$here/durable.lua|" \
    -e "s|\"--autostart=false\"|\"--autostart=false\", \"-S\", \"$SOCK\"|" \
    "$here/rex_durable.lua" >"$T/config/rex_durable.lua"
printf 'require("rex_durable")\n' >"$T/config/init.lua"
expect "rex config check passes" sh -c "'$REX' config check '$T/config/init.lua' >'$T/check.log' 2>&1"
R config reload >/dev/null
expect "rex do durable_status returns structured JSON" \
  sh -c "'$REX' --autostart=false -S '$SOCK' do durable_status | grep -q '\"version\":\"0.6.0\"'"
expect "rex do durable_status rejects undeclared arguments" \
  sh -c "! '$REX' --autostart=false -S '$SOCK' do durable_status bogus=1 >/dev/null 2>&1"
expect "rex do durable_reopen rejects undeclared arguments via Rex args schema" \
  sh -c "! '$REX' --autostart=false -S '$SOCK' do durable_reopen bogus=1 >/dev/null 2>&1"
expect "rex do durable_undo_close rejects undeclared arguments via Rex args schema" \
  sh -c "! '$REX' --autostart=false -S '$SOCK' do durable_undo_close bogus=1 >/dev/null 2>&1"

echo "7. Subagents & many tabs closing at once while Rex keeps running"
mkdir -p "$T/my proj/sub-droid" "$T/my proj/sub-codex"
HOME="$H" R do "$here/test/e2e_more.lua" action=sub "bin=$T/bin" "dir=$T/my proj" >/dev/null
sleep 3
D mode=save
listing=$(show)
expect "fx chat running a subagent is saved as the main chat" has_line '^sub 1\.1 chat fx FXP '
expect "agy chat running a subagent is saved as the main chat" \
  has_line '^sub 2\.1 chat agy 77777777-8888-4999-8000-aaaaaaaaaaaa '
expect "droid chat running a Task subagent is saved as the main chat" \
  has_line '^sub 3\.1 chat droid 00000000-0000-4000-8000-'
expect "droid Task subagent's newer session is not taken for the chat" \
  lacks_line '^sub 3\.1 chat droid 5ea1ed00-'
expect "codex chat running a Guardian review sub-thread is saved as the main chat" \
  has_line '^sub 4\.1 chat codex 00000000-0000-4000-8000-'
expect "codex Guardian sub-thread's newer rollout is not taken for the chat" \
  lacks_line '^sub 4\.1 chat codex 60a0d1a0-'
before_panes=$(printf '%s\n' "$listing" | grep -c '^work ')
HOME="$H" R do "$here/test/e2e_more.lua" action=close label=work >/dev/null
sleep 2
expect "the closed tabs' chats stopped" test "$(running "$T/bin/fx --resume FXA")" = 0
D mode=save >"$T/drop.log"
expect "the drop is noticed" grep -q 'closed at once' "$T/drop.log"
expect "a copy from before the drop is kept" sh -c "ls '$T/durable/checkpoints'/auto-before-drop-*.json >/dev/null"
D mode=repair dry_run=true >"$T/repair-dry.log"
expect "a dry run lists the missing tabs" grep -q 'would add work tab 1' "$T/repair-dry.log"
expect "a dry run opens nothing" test "$(running "$T/bin/fx --resume FXA")" = 0
D mode=repair >"$T/repair.log"
sleep 4
D mode=save
listing=$(show)
expect "repair brings back the fx chat" has_line '^work 1\.1 chat fx FXA '
expect "repair brings back the codex split" has_line "^work 1\.2 chat codex $CODEX_ID "
expect "repair brings back the claude chat" has_line "^work 2\.1 chat claude $CLAUDE_ID "
expect "repair brings back the pi split" has_line "^work 6\.1 chat pi $PI_ID "
expect "repair brings back the agy split" has_line "^work 6\.2 chat agy $AGY_ID "
expect "repair brings back the cursor-agent split" has_line "^work 8\.1 chat cursor-agent $CURSOR_ID "
expect "repair brings back the agent wrapper split" has_line "^work 8\.2 chat cursor-agent $AGENT_ID "
expect "repair brings back the amp split" has_line "^work 9\.1 chat amp $AMP_ID "
expect "repair brings back the devin split" has_line "^work 9\.2 chat devin $DEVIN_ID "
expect "repair brings back every pane" test "$(printf '%s\n' "$listing" | grep -c '^work ')" = "$before_panes"
expect "repair opens each chat once" test "$(running "$T/bin/fx --resume FXA")" = 1
expect "the fx subagent's chat was not touched" test "$(running "$T/bin/fx --resume FXP --child SUBC1")" = 1
D mode=repair >"$T/repair2.log"
sleep 2
expect "a second repair adds nothing" grep -q 'Added 0 tabs and 0 sessions' "$T/repair2.log"
expect "still one copy of each chat" test "$(running "$T/bin/fx --resume FXA")" = 1

echo "8. Undo closing a single tab and a whole session (durable_undo_close)"
rm -f "$T/durable/closed_tabs.json"
expect "empty undo stack reports clearly" \
  sh -c "'$REX' --autostart=false -S '$SOCK' do '$here/durable.lua' 'state_dir=$T/durable' notify=false mode=undo_close json=true | grep -q '\"restored\":false'"
D mode=save
# Focus tab 1 first so we prove undo_close switches focus to restored tab 6
R do -s work -e 'local v = rex.session.view{}; rex.session.focus_window{ window_id = v.windows[1].window_id }; return "ok"' >/dev/null
# Close work tab 6 (horizontal split: pi + agy with custom label)
HOME="$H" R do "$here/test/e2e_more.lua" action=close_tab label=work index=6 >/dev/null
sleep 2
expect "closed tab's pi and agy stopped" \
  sh -c "[ \"\$(pgrep -f -x '$T/bin/pi --model zhipu/glm-5.3 --thinking max --session $PI_ID' | wc -l | tr -d ' ')\" = 0 ] && [ \"\$(pgrep -f -x '$T/bin/agy --effort high --conversation $AGY_ID' | wc -l | tr -d ' ')\" = 0 ]"
D mode=save
expect "closed tab recorded in closed_tabs.json" test -f "$T/durable/closed_tabs.json"
D mode=undo_close dry_run=true json=true >"$T/undo-dry.json"
expect "undo dry_run previews closed tab without reopening" \
  sh -c "grep -q '\"kind\":\"window\"' '$T/undo-dry.json' && grep -q '\"window_index\":6' '$T/undo-dry.json' && [ \"\$(pgrep -f -x '$T/bin/agy --effort high --conversation $AGY_ID' | wc -l | tr -d ' ')\" = 0 ]"
D mode=undo_close json=true >"$T/undo-tab.json"
sleep 3
D mode=save
listing=$(show)
expect "undo_close JSON reports restored window" grep -q '"restored":true' "$T/undo-tab.json"
expect "pi split pane restored at original tab position 6" has_line "^work 6\.1 chat pi $PI_ID "
expect "agy split pane restored at original tab position 6" has_line "^work 6\.2 chat agy $AGY_ID "
expect "restored tab is focused as active window" \
  test "$(R do -s work -e 'local v = rex.session.view{}; return (v.active_window_id == v.windows[6].window_id) and "yes" or "no"')" = '"yes"'
UNDO_AGY_BLK=$(block "$listing" work 6.2)
expect "custom block label preserved on undo_close" \
  test "$(R do -s work -e "return rex.session.describe_block{ block_id = '$UNDO_AGY_BLK' }.block.label")" = '"agy-agent"'
expect "pi resumed once with kept flags" \
  test "$(running "$T/bin/pi --model zhipu/glm-5.3 --thinking max --session $PI_ID")" = 1
expect "agy resumed once with kept flags" \
  test "$(running "$T/bin/agy --effort high --conversation $AGY_ID")" = 1

# Kill the entire 'side' session and undo it
R kill side >/dev/null
sleep 2
expect "side session's fx chat stopped" test "$(running "$T/bin/fx --resume FXB")" = 0
D mode=save
D mode=undo_close json=true >"$T/undo-sess.json"
sleep 3
D mode=save
listing=$(show)
expect "undo_close JSON reports restored session" \
  sh -c "grep -q '\"restored\":true' '$T/undo-sess.json' && grep -q '\"kind\":\"session\"' '$T/undo-sess.json'"
expect "side session and its fx chat restored" has_line '^side 1\.1 chat fx FXB '
expect "fx FXB running once" test "$(running "$T/bin/fx --resume FXB")" = 1

# Concurrent double-undo: close 2 tabs (tab 2 claude and tab 7 droid), save, fire two undo_close in parallel
HOME="$H" R do "$here/test/e2e_more.lua" action=close_tab label=work index=7 >/dev/null
HOME="$H" R do "$here/test/e2e_more.lua" action=close_tab label=work index=2 >/dev/null
sleep 2
D mode=save
D mode=undo_close json=true >"$T/undo-race-1.json" &
u1=$!
D mode=undo_close json=true >"$T/undo-race-2.json" &
u2=$!
wait "$u1" "$u2"
sleep 3
D mode=save
listing=$(show)
expect "parallel undo_close restores two distinct tabs (no double restore)" \
  sh -c "grep -q '\"restored\":true' '$T/undo-race-1.json' && grep -q '\"restored\":true' '$T/undo-race-2.json' && [ \"\$(cat '$T/undo-race-1.json')\" != \"\$(cat '$T/undo-race-2.json')\" ]"
expect "claude restored once after parallel undo" \
  test "$(running "$T/bin/claude --resume $CLAUDE_ID")" = 1
expect "droid restored once after parallel undo" \
  test "$(running "$T/bin/droid --auto high --resume $DROID_ID")" = 1
expect "claude back at tab 2 after parallel undo" has_line "^work 2\.1 chat claude $CLAUDE_ID "
expect "droid back at tab 7 after parallel undo" has_line "^work 7\.1 chat droid $DROID_ID "

# Rapid sequential closes under the live watcher: close higher index (tab 7) first, then lower index (tab 2) 0.4s later.
# Undo #1 must restore tab 2 (most recently closed), and Undo #2 must restore tab 7 (earlier closed).
rm -f "$T/durable/closed_tabs.json"
env -u REX_SESSION -u REX_BLOCK -u REX_SERVER -u REX_CLIENT -u REX_CONFIG \
    -u PI_CODING_AGENT_DIR -u PI_CODING_AGENT_SESSION_DIR -u REX_DURABLE_STATE_DIR \
    -u XDG_CACHE_HOME -u XDG_DATA_HOME HOME="$H" \
  "$REX" --autostart=false -S "$SOCK" do "$here/durable.lua" --all mode=watch \
  "state_dir=$T/durable" notify=false >>"$T/watch-undo.log" 2>&1 &
watch_pid=$!
for _ in $(seq 1 20); do
  grep -q 'watching' "$T/watch-undo.log" && break
  sleep 0.2
done
sleep 0.5
HOME="$H" R do "$here/test/e2e_more.lua" action=close_tab label=work index=7 >/dev/null
sleep 0.4
HOME="$H" R do "$here/test/e2e_more.lua" action=close_tab label=work index=2 >/dev/null
sleep 0.6
stop_watcher
D mode=undo_close json=true >"$T/undo-lifo-1.json"
D mode=undo_close json=true >"$T/undo-lifo-2.json"
expect "rapid close LIFO: first undo restores most recently closed tab (tab 2 claude)" \
  sh -c "grep -q '\"window_index\":2' '$T/undo-lifo-1.json' && grep -q '$CLAUDE_ID' '$T/undo-lifo-1.json'"
expect "rapid close LIFO: second undo restores earlier closed tab (tab 7 droid)" \
  sh -c "grep -q '\"window_index\":7' '$T/undo-lifo-2.json' && grep -q '$DROID_ID' '$T/undo-lifo-2.json'"

# A new Codex writes its rollout only after the first message, and its daemon holds the file,
# so the last save before the close still says "conversation unknown". Closing the tab must
# look for the rollout again, and undo must not treat the daemon's handle as an open chat.
LATE_ID=33333333-4444-4555-8666-777777777777
mkdir -p "$T/late"
R do -e "
  local sid
  for _, s in ipairs(rex.call('session.list').sessions or {}) do
    if s.label == 'work' then sid = s.session_id end
  end
  rex.session.attach{ session_id = sid }
  rex.call('session.new_window', { session_id = sid, focus = false, layout = { block = {
    flavor = 'com.superlogical.terminal.shell',
    options = { cwd = '$T/late', initial_input = \"'$T/bin/codex' --no-rollout\\n\" } } } })
  return 'ok'
" >/dev/null
sleep 3
D mode=save
listing=$(show)
LATE_TAB=$(printf '%s\n' "$listing" | awk '$1 == "work" && $6 == "--no-rollout" { split($2, a, "."); print a[1] }')
expect "codex without a rollout saved as conversation unknown" test -n "$LATE_TAB"
mkdir -p "$H/.codex/sessions/2026/11/21"
printf '{"type":"session_meta","payload":{"id":"%s","cwd":"%s"}}\n' "$LATE_ID" "$T/late" \
  >"$H/.codex/sessions/2026/11/21/rollout-2026-11-21T02-30-19-$LATE_ID.jsonl"
# Codex 0.171+ keeps the rollout open in its background app-server after the chat exits.
bash -c 'exec 3<"$1"; exec -a "codex app-server" sleep 600' _ \
  "$H/.codex/sessions/2026/11/21/rollout-2026-11-21T02-30-19-$LATE_ID.jsonl" &
daemon_pid=$!
rm -f "$T/durable/closed_tabs.json"
HOME="$H" R do "$here/test/e2e_more.lua" action=close_tab label=work "index=$LATE_TAB" >/dev/null
sleep 1
D mode=save
D mode=undo_close json=true >"$T/undo-late.json"
sleep 3
kill "$daemon_pid" 2>/dev/null || true; wait "$daemon_pid" 2>/dev/null || true; daemon_pid=""
expect "undo resumes a codex whose rollout appeared after the last save" \
  test "$(running "$T/bin/codex resume $LATE_ID")" = 1

echo
echo "$passed passed, $failed failed"
[ "$failed" = 0 ]
