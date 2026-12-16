-- Unit tests for durable.lua. They run in Rex's own Lua and only read/use temp state:
--
--   rex do test/unit.lua root="$PWD"     (from the repository root)
--
-- test/e2e.sh runs them for you.

REX_DURABLE_LIB = true
local here = rex.args.root or (debug.getinfo(1, "S").source:match("^@(.*)/test/[^/]*$")) or "."
local M = dofile(here .. "/durable.lua")
local HOME = os.getenv("HOME")

local stats = { passed = 0, failed = 0 }

local function show(v)
  if type(v) == "table" then return rex.json.encode(v) end
  return tostring(v)
end

local function check(name, got, want)
  if show(got) == show(want) then
    stats.passed = stats.passed + 1
  else
    stats.failed = stats.failed + 1
    print("FAIL " .. name .. "\n  got:  " .. show(got) .. "\n  want: " .. show(want))
  end
end

local function new_fx(_, option) return option ~= "--sessions-v2" end
local function old_fx() return true end

-- A chat that runs subagents holds their locks too: save the main chat.
local function reader(path)
  if path:find("/SUB1/", 1, true) then return '{"kind":"session_created","id":"SUB1","role":"child","parent":"MAIN1"}' end
  if path:find("/SUB2/", 1, true) then return '{"kind":"session_created","id":"SUB2","role":"child","parent":"SUB1"}' end
  return '{"kind":"session_created","role":"root"}'
end
local v2 = HOME .. "/.fx/sessions/v2/"
check("main chat wins over its subagent",
  { M.fx_session({ v2 .. "SUB1/lock", v2 .. "MAIN1/lock" }, nil, reader) }, { "MAIN1", "v2" })
check("only subagent locks: follow the owners to the main chat",
  { M.fx_session({ v2 .. "SUB2/lock" }, nil, reader) }, { "MAIN1", "v2" })
check("no log: a main chat", { M.fx_session({ v2 .. "PLAIN/lock" }, nil, function() return nil end) }, { "PLAIN", "v2" })

-- Antigravity CLI (agy) session detection & subagent disambiguation
local agy_main = "92a03d59-a6ae-4417-9c3c-4dd05e31bfa9"
local agy_sub = "11111111-2222-4333-8444-555555555555"
local agy_base = HOME .. "/.gemini/antigravity-cli/"
check("agy single brain dir",
  { M.agy_session({ "/usr/lib/dyld", agy_base .. "brain/" .. agy_main }, HOME) },
  { agy_main, agy_base .. "brain/" .. agy_main })
check("agy single conversations db-shm",
  { M.agy_session({ agy_base .. "conversations/" .. agy_main .. ".db-shm" }, HOME) },
  { agy_main, agy_base .. "brain/" .. agy_main })
check("agy other profile ignored",
  M.agy_session({ "/tmp/other-home/.gemini/antigravity-cli/brain/" .. agy_main }, HOME), nil)
local function agy_reader(path)
  if path:find(agy_main, 1, true) then
    return '{"tool_calls":[{"name":"invoke_subagent"}],"content":"conversationId: ' .. agy_sub .. '"}'
  end
  return '{"step_index":0,"content":"subagent task"}'
end
check("agy main chat wins over subagent even when subagent listed first",
  { M.agy_session({ agy_base .. "brain/" .. agy_sub, agy_base .. "brain/" .. agy_main }, HOME, agy_reader) },
  { agy_main, agy_base .. "brain/" .. agy_main })
local function agy_mutual_reader(path)
  if path:find(agy_main, 1, true) then
    return '{"step_index":0,"source":"USER_EXPLICIT","content":"run audit"}\n'
      .. '{"tool_calls":[{"name":"invoke_subagent"}],"content":"conversationId: ' .. agy_sub .. '"}\n'
      .. '{"content":"[Message] timestamp=2026-12-08T00:00:00Z sender=' .. agy_sub .. ' content=done"}\n'
  end
  if path:find(agy_sub, 1, true) then
    return '{"step_index":0,"content":"boot"}\n'
      .. '{"step_index":1,"content":"[Message] timestamp=2026-12-08T00:00:00Z sender=' .. agy_main .. ' content=task"}\n'
  end
end
check("agy mutual references: parent wins when subagent listed first",
  { M.agy_session({ agy_base .. "brain/" .. agy_sub, agy_base .. "brain/" .. agy_main }, HOME, agy_mutual_reader) },
  { agy_main, agy_base .. "brain/" .. agy_main })
check("agy mutual references: parent wins when parent listed first",
  { M.agy_session({ agy_base .. "brain/" .. agy_main, agy_base .. "brain/" .. agy_sub }, HOME, agy_mutual_reader) },
  { agy_main, agy_base .. "brain/" .. agy_main })
local function agy_sender_only_reader(path)
  if path:find(agy_main, 1, true) then
    return '{"tool_calls":[{"name":"invoke_subagent"}],"content":"conversationId: ' .. agy_sub .. '"}'
  end
  return '{"content":"[Message] sender=' .. agy_main .. ' content=task"}'
end
check("agy mutual references without USER_EXPLICIT: sender= identifies child",
  { M.agy_session({ agy_base .. "brain/" .. agy_sub, agy_base .. "brain/" .. agy_main }, HOME, agy_sender_only_reader) },
  { agy_main, agy_base .. "brain/" .. agy_main })

-- Pi slug & session detection
check("pi slug normal path", M.pi_slug("/Users/alice/Developer/work/my-app"),
  "--Users-alice-Developer-work-my-app--")
check("pi slug keeps dots, underscores, tildes, spaces",
  M.pi_slug("/Users/me/.herdr/my_proj/iCloud~obsidian/my docs/"),
  "--Users-me-.herdr-my_proj-iCloud~obsidian-my docs--")
local pi_id = "01a1ed70-0f42-7352-8e29-dca044c16b6d"
local pi_file = HOME .. "/.pi/agent/sessions/--Users-me-proj--/2026-11-18T06-55-06-562Z_" .. pi_id .. ".jsonl"
check("pi open session file", { M.pi_session({ pi_file }, HOME) }, { pi_id, pi_file })

-- Factory Droid slug & session detection
local droid_id = "eeeeeeee-5555-4555-8555-eeeeeeeeeeee"
local droid_file = HOME .. "/.factory/sessions/-Users-alice-Developer-rex-durable/" .. droid_id .. ".jsonl"
local droid_settings = HOME .. "/.factory/sessions/-Users-alice-Developer-rex-durable/" .. droid_id .. ".settings.json"
check("droid slug normal path", M.droid_slug("/Users/alice/Developer/rex-durable"),
  "-Users-alice-Developer-rex-durable")
check("droid slug keeps dots, underscores, spaces",
  M.droid_slug("/Users/alice/.herdr/my_proj/my docs/"),
  "-Users-alice-.herdr-my_proj-my docs")
check("droid open jsonl file", { M.droid_session({ droid_file }, HOME) }, { droid_id, droid_file })
check("droid open settings.json maps to jsonl",
  { M.droid_session({ droid_settings }, HOME) }, { droid_id, droid_file })
check("droid session started by a Task is a subagent's",
  M.droid_is_subagent({ type = "session_start", id = "w", callingSessionId = droid_id }), true)
check("droid session with no calling session is a main session",
  M.droid_is_subagent({ type = "session_start", id = droid_id }), false)
check("droid empty calling session is a main session", M.droid_is_subagent({ callingSessionId = "" }), false)
check("droid unreadable header is not taken for a subagent's", M.droid_is_subagent(nil), false)

check("md5 known vector", M.md5("hello"), "5d41402abc4b2a76b9719d911017c592")
check("md5 empty string", M.md5(""), "d41d8cd98f00b204e9800998ecf8427e")
local cur_id = "ffffffff-6666-4666-8666-ffffffffffff"
local cur_id2 = "12121212-6666-4666-8666-121212121212"
local cur_hash = M.md5("/Users/alice/proj")
local cur_base = HOME .. "/.cursor/chats/" .. cur_hash .. "/"
check("cursor-agent open store.db-wal maps to store.db",
  { M.cursor_agent_session({ cur_base .. cur_id .. "/store.db-wal" }, HOME) },
  { cur_id, cur_base .. cur_id .. "/store.db" })
check("cursor-agent other profile ignored",
  M.cursor_agent_session({ "/tmp/other/.cursor/chats/" .. cur_hash .. "/" .. cur_id .. "/store.db" }, HOME), nil)
local function cur_meta_reader(path)
  if path:find(cur_id, 1, true) then
    return '{"hasConversation":true,"updatedAtMs":2000}'
  end
  if path:find(cur_id2, 1, true) then
    return '{"hasConversation":false,"updatedAtMs":9000}'
  end
end
check("cursor-agent prefers hasConversation over newer empty chat",
  { M.cursor_agent_session({ cur_base .. cur_id2 .. "/store.db", cur_base .. cur_id .. "/store.db" }, HOME, cur_meta_reader) },
  { cur_id, cur_base .. cur_id .. "/store.db" })
local function cur_newer_reader(path)
  if path:find(cur_id, 1, true) then
    return '{"hasConversation":true,"updatedAtMs":1000}'
  end
  if path:find(cur_id2, 1, true) then
    return '{"hasConversation":true,"updatedAtMs":5000}'
  end
end
check("cursor-agent prefers highest updatedAtMs among active chats",
  { M.cursor_agent_session({ cur_base .. cur_id .. "/store.db", cur_base .. cur_id2 .. "/store.db" }, HOME, cur_newer_reader) },
  { cur_id2, cur_base .. cur_id2 .. "/store.db" })

-- Amp session detection
local amp_id1 = "T-01a239f7-266f-74f2-b463-5043dac540bf"
local amp_id2 = "T-01a239f7-266f-74f2-b463-5043dac540c0"
local amp_cache = HOME .. "/.cache"
local amp_log1 = amp_cache .. "/amp/logs/threads/" .. amp_id1 .. ".log"
local amp_log2 = amp_cache .. "/amp/logs/threads/" .. amp_id2 .. ".log"
check("amp single open thread log",
  { M.amp_session({ "/usr/lib/dyld", amp_log1 }, amp_cache) }, { amp_id1, amp_log1 })
check("amp trailing slash on cache_dir",
  { M.amp_session({ amp_log1 }, amp_cache .. "/") }, { amp_id1, amp_log1 })
check("amp other cache dir ignored",
  M.amp_session({ "/tmp/other-cache/amp/logs/threads/" .. amp_id1 .. ".log" }, amp_cache), nil)
check("amp multiple open thread logs picks highest mtime",
  { M.amp_session({ amp_log1, amp_log2 }, amp_cache, function() return { [amp_log1] = 200, [amp_log2] = 100 } end) },
  { amp_id1, amp_log1 })
check("amp multiple open thread logs tie-breaks by later order",
  { M.amp_session({ amp_log1, amp_log2 }, amp_cache, function() return { [amp_log1] = 200, [amp_log2] = 200 } end) },
  { amp_id2, amp_log2 })

-- Devin session detection
local devin_id1 = "voracious-salmon"
local devin_id2 = "01a239f7-266f-74f2-b463-5043dac540bf"
local devin_data = HOME .. "/.local/share"
local devin_lock1 = devin_data .. "/devin/cli/session_locks/" .. devin_id1 .. ".lock"
local devin_lock2 = devin_data .. "/devin/cli/session_locks/" .. devin_id2 .. ".lock"
check("devin single open lock file (slug)",
  { M.devin_session({ devin_lock1 }, devin_data) }, { devin_id1, devin_lock1 })
check("devin trailing slash on data_dir",
  { M.devin_session({ devin_lock1 }, devin_data .. "/") }, { devin_id1, devin_lock1 })
check("devin other data dir ignored",
  M.devin_session({ "/tmp/other-data/devin/cli/session_locks/" .. devin_id1 .. ".lock" }, devin_data), nil)
check("devin multiple open lock files picks highest mtime",
  { M.devin_session({ devin_lock1, devin_lock2 }, devin_data, function() return { [devin_lock1] = 100, [devin_lock2] = 300 } end) },
  { devin_id2, devin_lock2 })

-- Child PID parsing
check("parse_child_pids filters to requested parents",
  M.parse_child_pids("  101 100\n  102 100\n  201 200\n  301 1\n", { [100] = true }),
  { [100] = { 101, 102 } })
check("parse_child_pids returns all parents when filter is nil",
  M.parse_child_pids("  101 100\n  201 200\n", nil),
  { [100] = { 101 }, [200] = { 201 } })

-- Many tabs closed at once
local function snap_with(tabs, chats)
  local windows = {}
  for i = 1, tabs do
    windows[i] = { layout = { pane = { kind = i <= chats and "chat" or "shell", app = "fx", id = "C" .. i } } }
  end
  return { sessions = { { label = "s", windows = windows } } }
end
check("big drop: most tabs gone", M.big_drop(snap_with(10, 8), snap_with(2, 1)), true)
check("no drop: one tab closed", M.big_drop(snap_with(10, 8), snap_with(9, 7)), false)
check("no drop: only two tabs gone", M.big_drop(snap_with(3, 3), snap_with(1, 1)), false)
check("big drop: chats stopped, tabs stayed", M.big_drop(snap_with(10, 8), snap_with(10, 2)), true)

-- Repair: what is missing compared with a save
local saved_r = { sessions = {
  { session_id = "s1", label = "work", windows = {
    { layout = { pane = { block_id = "k1", kind = "chat", app = "fx", id = "A" } } },
    { layout = { pane = { block_id = "k2", kind = "shell", cwd = "/w" } } },
    { layout = { pane = { block_id = "k3", kind = "chat", app = "fx", id = "B" } } },
  } },
  { session_id = "gone", label = "old", windows = {
    { layout = { pane = { block_id = "k9", kind = "shell", cwd = "/w" } } },
  } },
} }
local live_r = { sessions = { { session_id = "s1", label = "work", windows = {
  { layout = { pane = { block_id = "k1", kind = "chat", app = "fx", id = "A" } } },
} } } }
local function actions(open)
  local out = {}
  for _, a in ipairs(M.plan_repair(saved_r, live_r, open)) do
    out[#out + 1] = a.kind == "session" and ("session " .. a.saved.label) or (a.label .. " tab " .. a.index)
  end
  return out
end
check("repair adds missing tabs and sessions", actions({}), { "work tab 2", "work tab 3", "session old" })
check("repair skips a tab whose chat is open elsewhere", actions({ ["fx:B"] = true }), { "work tab 2", "session old" })
saved_r.sessions[1].windows[2].window_id = "window:saved-2"
table.insert(live_r.sessions[1].windows, { window_id = "window:new-2",
  layout = { pane = { block_id = "k2-new", kind = "shell", cwd = "/w" } } })
local again = {}
for _, a in ipairs(M.plan_repair(saved_r, live_r, {}, { ["window:saved-2"] = "window:new-2" })) do
  again[#again + 1] = a.kind == "session" and ("session " .. a.saved.label) or (a.label .. " tab " .. a.index)
end
check("repair doesn't add a tab it already put back", again, { "work tab 3", "session old" })

-- ps and lsof output
check("etime seconds", M.parse_etime("05:07"), 307)
check("etime hours", M.parse_etime("1:02:03"), 3723)
check("etime days", M.parse_etime("2-01:00:00"), 2 * 86400 + 3600)
local ps = M.parse_ps("  101 01:00 /usr/bin/fx --resume abc\n  202 2-00:00:01 zsh\n")
check("ps args", ps[101].args, "/usr/bin/fx --resume abc")
check("ps age", ps[202].age, 2 * 86400 + 1)
local files = M.parse_lsof("p101\nfcwd\nn/tmp\np202\nn/a b/c.jsonl\n")
check("lsof files", files, { [101] = { "/tmp" }, [202] = { "/a b/c.jsonl" } })

-- Which conversation a chat is on
check("fx v2 lock", { M.fx_session({ "/x", HOME .. "/.fx/sessions/v2/Xy7_q-Z/lock" }) }, { "Xy7_q-Z", "v2" })
check("fx v1 lock", { M.fx_session({ HOME .. "/.fx/sessions/AbC123/session.lock" }) }, { "AbC123", "v1" })
check("fx other profile", M.fx_session({ "/tmp/aig-fx-home/.fx/sessions/v2/X/lock" }), nil)
local rollout = HOME .. "/.codex/sessions/2026/11/13/rollout-2026-11-13T10-00-00-aaaaaaaa-1111-4222-8333-bbbbbbbbbbbb.jsonl"
local guardian_rollout = HOME .. "/.codex/sessions/2026/11/13/rollout-2026-11-13T10-01-00-60a0d1a0-1111-4222-8333-bbbbbbbbbbbb.jsonl"
check("codex rollout", (M.codex_session({ rollout })), "aaaaaaaa-1111-4222-8333-bbbbbbbbbbbb")
check("codex_is_subagent: normal user thread is false",
  M.codex_is_subagent({ type = "session_meta", payload = { id = "aaaaaaaa-1111-4222-8333-bbbbbbbbbbbb", cwd = "/w" } }), false)
check("codex_is_subagent: guardian_review with parent_thread_id is true",
  M.codex_is_subagent({ type = "session_meta", payload = {
    id = "60a0d1a0-1111-4222-8333-bbbbbbbbbbbb",
    parent_thread_id = "aaaaaaaa-1111-4222-8333-bbbbbbbbbbbb",
    thread_source = "guardian_review",
    source = { subagent = { other = "guardian" } },
  } }), true)
check("codex_is_subagent: direct payload with source.subagent is true",
  M.codex_is_subagent({ source = { subagent = "review" } }), true)
check("codex_is_subagent: source.subagent false is false",
  M.codex_is_subagent({ source = { subagent = false } }), false)
check("codex_is_subagent: thread_source guardian_review alone is true",
  M.codex_is_subagent({ thread_source = "guardian_review" }), true)
check("codex_is_subagent: nil or non-table is false",
  { M.codex_is_subagent(nil), M.codex_is_subagent("bad") }, { false, false })
local function codex_guardian_reader(path)
  if path == guardian_rollout then
    return '{"type":"session_meta","payload":{"id":"60a0d1a0-1111-4222-8333-bbbbbbbbbbbb","parent_thread_id":"aaaaaaaa-1111-4222-8333-bbbbbbbbbbbb","thread_source":"guardian_review","source":{"subagent":{"other":"guardian"}}}}'
  end
  return '{"type":"session_meta","payload":{"id":"aaaaaaaa-1111-4222-8333-bbbbbbbbbbbb","cwd":"/w"}}'
end
check("codex_session skips guardian rollout when main rollout also open",
  { M.codex_session({ guardian_rollout, rollout }, HOME, codex_guardian_reader) },
  { "aaaaaaaa-1111-4222-8333-bbbbbbbbbbbb", rollout })
check("codex_session falls back to parent_thread_id when only guardian rollout open",
  { M.codex_session({ guardian_rollout }, HOME, codex_guardian_reader) },
  { "aaaaaaaa-1111-4222-8333-bbbbbbbbbbbb", nil })

-- resolve_chats
-- A shared app-server owns the rollouts. Require a Codex-owned
-- terminal title and a unique match before resuming a chat.
do
  local a, b = "aaaaaaaa-1111-4222-8333-bbbbbbbbbbbb", "bbbbbbbb-1111-4222-8333-cccccccccccc"
  local second = HOME .. "/.codex/sessions/2026/11/13/rollout-date-" .. b .. "_" .. a .. ".jsonl"
  local function row(id, name) return rex.json.encode({ id = id, thread_name = name }) end
  local function resolve(opts)
    opts = opts or {}
    local panes = {}
    for i = 1, 2 do
      panes[i] = { kind = "chat", app = "codex", block_id = "b" .. i, pid = i,
                   cwd = "/repo/demo", argv = { "codex" } }
    end
    if opts.single then panes[2] = nil end
    local codex = {
      owners = { [1] = opts.owner or "codex", [2] = "codex" },
      titles = {
        b1 = { owner = { name = "codex", pid = opts.pid or 1 }, title = opts.title or "⠹ Alpha | demo" },
        b2 = { owner = { name = "codex", pid = 2 }, title = "Beta | demo" },
      },
      files = { second, guardian_rollout, rollout },
      index_text = table.concat({ row(a, "Old"), "bad row", row(b, "Beta"),
        row(a, opts.name or "Alpha"), row("60a0d1a0-1111-4222-8333-bbbbbbbbbbbb", "Beta") }, "\n"),
      reader = function(path)
        if path == guardian_rollout then return codex_guardian_reader(path) end
        return rex.json.encode({ type = "session_meta", payload = {
          id = path == rollout and a or b, originator = "codex-tui",
          cwd = path == rollout and opts.cwd or "/repo/demo" } })
      end,
    }
    if opts.missing then codex.titles = {} end
    if opts.report then codex.titles.b1 = opts.report end
    M.resolve_chats(panes, { ps = {}, now = 1000, codex = codex }, opts.carried, opts.claimed,
      function() return "wrong-file-by-mtime" end)
    if opts.closed then
      M.refresh_closed({ { window = { layout = { pane = panes[1] } } } }, {},
        function() return "wrong-file-on-close" end)
    end
    if opts.single then return panes[1].id or panes[1].kind end
    return { panes[1].id or panes[1].kind, panes[2].id or panes[2].kind }
  end
  check("shared Codex: same cwd, spinner, renamed thread and metadata ID differing from filename suffix", resolve(), { a, b })
  check("shared Codex: single pane with stale title PID", resolve({ single = true, pid = 3 }), "program")
  check("shared Codex: no title reports", resolve({ single = true, missing = true }), "program")
  check("shared Codex: verified wrapper owns its title", resolve({ single = true, owner = "node",
    report = { owner = { name = "node", pid = 1 }, title = "Alpha | demo" } }), a)
  check("shared Codex: a different process name cannot reuse the same PID", resolve({ single = true,
    report = { owner = { name = "node", pid = 1 }, title = "Alpha | demo" } }), "program")
  check("shared Codex: malformed title report", resolve({ single = true, report = 42 }), "program")
  check("shared Codex: invalid title type", resolve({ single = true,
    report = { owner = { name = "codex", pid = 1 }, title = 42 } }), "program")
  check("shared Codex: invalid owner", resolve({ single = true,
    report = { owner = {}, title = "Alpha | demo" } }), "program")
  check("shared Codex: stale owner cannot inherit the previous conversation", resolve({ pid = 3,
    carried = { b1 = { app = "codex", cwd = "/repo/demo", id = a } } }), { "program", b })
  check("shared Codex: closing an unmatched pane cannot claim a late rollout",
    resolve({ single = true, title = "Unknown | demo", closed = true }), "program")
  check("shared Codex: stale title owner", resolve({ pid = 3 }), { "program", b })
  check("shared Codex: same basename in another directory", resolve({ cwd = "/other/demo" }), { "program", b })
  check("shared Codex: no prefix matching", resolve({ title = "Al... | demo" }), { "program", b })
  check("shared Codex: a new title awaiting indexing cannot take the newest unrelated rollout",
    resolve({ single = true, title = "Unindexed | demo" }), "program")
  check("shared Codex: two IDs named Beta", resolve({ name = "Beta" }), { "program", "program" })
  check("shared Codex: even one pane must not choose between two Beta threads",
    resolve({ single = true, name = "Beta", title = "Beta | demo" }), "program")
  check("shared Codex: two panes displaying Beta", resolve({ title = "Beta | demo" }), { "program", "program" })
  check("shared Codex: another pane claimed Alpha", resolve({ claimed = { ["codex:" .. a] = true } }), { "program", b })
  check("summary flags chats without IDs", (M.summary({ sessions = { { windows = {
    { layout = { pane = { kind = "program", pending_app = "codex", note = "conversation unknown" } } },
  } } } })), "1 sessions, 1 tabs, 0 chats, 1 other programs (1 unresolved codex)")
end
local single_new = { kind = "chat", app = "codex", block_id = "b1", cwd = "/proj", argv = { "codex" }, pid = 1 }
M.resolve_chats({ single_new }, { ps = {}, now = 1000 },
  { b1 = { app = "codex", cwd = "/proj", id = "ID1", argv = { "codex", "-m", "gpt-5" } } },
  {},
  function() return "ID2", "/f/2.jsonl" end)
check("resolve_chats: single-pane /new updates to newer unclaimed session instead of locking to carried ID",
  { single_new.kind, single_new.id, single_new.session_file },
  { "chat", "ID2", "/f/2.jsonl" })

local single_idle = { kind = "chat", app = "codex", block_id = "b1", cwd = "/proj", argv = { "codex" }, pid = 1 }
M.resolve_chats({ single_idle }, { ps = {}, now = 1000 },
  { b1 = { app = "codex", cwd = "/proj", id = "ID1", argv = { "codex", "-m", "gpt-5" } } },
  {},
  function() return nil end)
check("resolve_chats: single-pane idle falls back to carried ID and argv",
  { single_idle.kind, single_idle.id, single_idle.argv },
  { "chat", "ID1", { "codex", "-m", "gpt-5" } })

local r_p1 = { kind = "chat", app = "codex", block_id = "b1", cwd = "/proj", argv = { "codex" }, pid = 1 }
local r_p2 = { kind = "chat", app = "codex", block_id = "b2", cwd = "/proj", argv = { "codex" }, pid = 2 }
local r_calls, r_saw_claimed = 0, false
M.resolve_chats({ r_p1, r_p2 }, { ps = {}, now = 1000 },
  { b1 = { app = "codex", cwd = "/proj", id = "ID1", argv = { "codex", "-m", "gpt-5" } } },
  {},
  function(pane, _, claimed)
    r_calls = r_calls + 1
    r_saw_claimed = claimed["codex:ID1"] == true
    if not claimed["codex:ID1"] then return "ID1", "/f/1.jsonl" end
    return "ID2", "/f/2.jsonl"
  end)
check("resolve_chats: multi-pane carries existing tab and resolves new tab with claimed map",
  { r_p1.id, r_p1.argv, r_p2.id, r_p2.session_file, r_calls, r_saw_claimed },
  { "ID1", { "codex", "-m", "gpt-5" }, "ID2", "/f/2.jsonl", 1, true })

local d_p1 = { kind = "chat", app = "codex", block_id = "b1", cwd = "/proj", argv = { "codex" }, pid = 1 }
local d_p2 = { kind = "chat", app = "codex", block_id = "b2", cwd = "/proj", argv = { "codex" }, pid = 2 }
M.resolve_chats({ d_p1, d_p2 }, { ps = {}, now = 1000 },
  { b1 = { app = "codex", cwd = "/proj", id = "ID1" } },
  {},
  function() return "ID1", "/f/1.jsonl" end)
check("resolve_chats: claimed ID is never double-assigned to second pane",
  { d_p1.kind, d_p1.id, d_p2.kind, d_p2.note, d_p2.pending_app },
  { "chat", "ID1", "program", "conversation unknown", "codex" })

local u_p1 = { kind = "chat", app = "codex", block_id = "u1", cwd = "/proj", argv = { "codex" }, pid = 1 }
local u_p2 = { kind = "chat", app = "codex", block_id = "u2", cwd = "/proj", argv = { "codex" }, pid = 2 }
local u_calls = 0
M.resolve_chats({ u_p1, u_p2 }, { ps = {}, now = 1000 }, {}, {}, function()
  u_calls = u_calls + 1
  return "ID9", "/f/9.jsonl"
end)
check("resolve_chats: two truly unresolved panes in same cwd both stay conversation unknown",
  { u_p1.kind, u_p1.note, u_p2.kind, u_p2.note, u_calls },
  { "program", "conversation unknown", "program", "conversation unknown", 0 })

local nfb_amp = { kind = "chat", app = "amp", block_id = "a1", cwd = "/proj", argv = { "amp" }, pid = 3 }
local nfb_devin = { kind = "chat", app = "devin", block_id = "dv1", cwd = "/proj", argv = { "devin" }, pid = 4 }
local nfb_calls = 0
M.resolve_chats({ nfb_amp, nfb_devin }, { ps = {}, now = 1000 }, {}, {}, function()
  nfb_calls = nfb_calls + 1
  return "SHOULD_NOT_BE_CALLED", "/f/x"
end)
check("resolve_chats: no_file_fallback apps downgrade without pending_app or resolver call",
  { nfb_amp.kind, nfb_amp.note, nfb_amp.pending_app,
    nfb_devin.kind, nfb_devin.note, nfb_devin.pending_app, nfb_calls },
  { "program", "conversation unknown", nil, "program", "conversation unknown", nil, 0 })

-- prune_reopened
local pr_snap = {
  server = { instance_id = "inst-1" },
  sessions = { { windows = {
    { layout = { pane = { block_id = "b_chat", kind = "chat", app = "codex", id = "ID1" } } },
    { layout = { pane = { block_id = "b_shell_fresh", kind = "shell", cwd = "/w" } } },
    { layout = { pane = { block_id = "b_shell_stale", kind = "shell", cwd = "/w" } } },
    { layout = { pane = { block_id = "b_other", kind = "program", argv = { "vim" } } } },
  } } },
}
local pr_state = {
  reopened_instance = "inst-1",
  reopened = {
    b_chat = { app = "codex", id = "ID1", at = 1000 },
    b_gone = { app = "codex", id = "ID2", at = 1000 },
    b_shell_fresh = { app = "codex", id = "ID3", at = 1000 },
    b_shell_stale = { app = "codex", id = "ID4", at = 950 },
    b_other = { app = "codex", id = "ID5", at = 1000 },
  },
}
local pr_changed = M.prune_reopened(pr_snap, pr_state, 1020)
check("prune_reopened: prunes resolved chat, gone block, non-matching program, and expired shell; keeps fresh shell",
  { pr_changed, pr_state.reopened.b_chat, pr_state.reopened.b_gone, pr_state.reopened.b_shell_stale,
    pr_state.reopened.b_other, pr_state.reopened.b_shell_fresh and pr_state.reopened.b_shell_fresh.id },
  { true, nil, nil, nil, nil, "ID3" })
check("prune_reopened: second pass with no stale entries returns false",
  M.prune_reopened(pr_snap, pr_state, 1025), false)
check("prune_reopened: ignores different server instance",
  M.prune_reopened({ server = { instance_id = "inst-other" }, sessions = {} }, pr_state, 2000), false)
check("prune_reopened: preserves fresh shell entry after ignored instance check",
  pr_state.reopened.b_shell_fresh and pr_state.reopened.b_shell_fresh.id, "ID3")
check("claude slug", M.claude_slug("/Users/me/my.proj"), "-Users-me-my-proj")
local claude_file = HOME .. "/.claude/projects/-Users-me/cccccccc-4444-4555-8666-dddddddddddd.jsonl"
check("claude file", (M.claude_session({ claude_file })), "cccccccc-4444-4555-8666-dddddddddddd")
local uuid = "cccccccc-4444-4555-8666-dddddddddddd"
check("claude --resume", M.argv_session("claude", { "claude", "--resume", uuid }), uuid)
check("claude --resume=", M.argv_session("claude", { "claude", "--resume=" .. uuid }), uuid)
check("codex resume", M.argv_session("codex", { "codex", "resume", uuid }), uuid)
check("codex resume with flags before id", M.argv_session("codex", { "codex", "resume", "-m", "gpt-5", uuid }), uuid)
check("codex --last", M.argv_session("codex", { "codex", "resume", "--last" }), nil)
check("droid --resume", M.argv_session("droid", { "droid", "--resume", droid_id }), droid_id)
check("droid -r", M.argv_session("droid", { "droid", "-r", droid_id }), droid_id)
check("droid resume subcommand with flags", M.argv_session("droid", { "droid", "resume", "--auto", "high", droid_id }), droid_id)
check("droid interactive resume without id", M.argv_session("droid", { "droid", "resume" }), nil)
check("agy --conversation", M.argv_session("agy", { "agy", "--conversation", agy_main }), agy_main)
check("agy --conversation=", M.argv_session("agy", { "agy", "--conversation=" .. agy_main }), agy_main)
check("agy --switch", M.argv_session("agy", { "agy", "--switch", agy_main }), agy_main)
check("pi --session id", M.argv_session("pi", { "pi", "--session", pi_id }), pi_id)
check("pi --session-id", M.argv_session("pi", { "pi", "--session-id", pi_id }), pi_id)
check("pi --session path", { M.argv_session("pi", { "pi", "--session=" .. pi_file }) }, { pi_id, pi_file })
check("cursor-agent --resume", M.argv_session("cursor-agent", { "cursor-agent", "--resume", cur_id }), cur_id)
check("cursor-agent --resume=", M.argv_session("cursor-agent", { "agent", "--resume=" .. cur_id }), cur_id)
check("cursor-agent resume subcommand with flags",
  M.argv_session("cursor-agent", { "agent", "resume", "--model", "opus", cur_id }), cur_id)
check("cursor-agent resume after wrapper args",
  M.argv_session("cursor-agent", { "agent", "--use-system-ca", "/opt/cursor-agent/versions/1/index.js", "--resume", cur_id }), cur_id)
check("cursor-agent -w does not swallow resume UUID",
  M.argv_session("cursor-agent", { "agent", "resume", "-w", cur_id }), cur_id)
check("cursor-agent --workspace UUID is not mistaken for resume",
  M.argv_session("cursor-agent", { "agent", "--workspace", cur_id }), nil)
check("amp threads continue with thread id",
  M.argv_session("amp", { "amp", "threads", "continue", amp_id1 }), amp_id1)
check("amp threads c with options and ampcode URL",
  M.argv_session("amp", { "amp", "--model", "opus", "threads", "c", "https://ampcode.com/threads/" .. amp_id1 }), amp_id1)
check("amp threads continue without id returns nil",
  M.argv_session("amp", { "amp", "threads", "continue" }), nil)
check("amp threads list returns nil",
  M.argv_session("amp", { "amp", "threads", "list" }), nil)
check("devin --resume slug",
  M.argv_session("devin", { "devin", "--resume", devin_id1 }), devin_id1)
check("devin -r slug",
  M.argv_session("devin", { "devin", "-r", devin_id1 }), devin_id1)
check("devin --resume=uuid",
  M.argv_session("devin", { "devin", "--model", "opus", "--resume=" .. devin_id2 }), devin_id2)
check("devin -r=slug",
  M.argv_session("devin", { "devin", "-r=" .. devin_id1 }), devin_id1)
check("devin --resume followed by flag returns nil",
  M.argv_session("devin", { "devin", "--resume", "--sandbox" }), nil)
check("claude via node", M.is_app("claude", "node", { "node", "/usr/local/bin/claude" }), true)
check("pi via node", M.is_app("pi", "node", { "node", "/Users/me/.bun/bin/pi" }), true)
check("pi via bun package", M.is_app("pi", "bun", { "bun", "/opt/pi-coding-agent/dist/cli.js" }), true)
check("pi via Rex terminal.process script field",
  M.is_app("pi", { name = "node", script = "/opt/pi-coding-agent/dist/cli.js" }, {}), true)
check("pi via Rex terminal.process invoked_path field",
  M.is_app("pi", { name = "node", invoked_path = "/Users/alice/.bun/bin/pi" }, {}), true)
check("pi via Rex terminal.process argv0 field",
  M.is_app("pi", { name = "node", argv0 = "pi" }, {}), true)
check("pi binary", M.is_app("pi", "pi", { "pi" }), true)
check("agy binary", M.is_app("agy", "agy", { "/Users/me/.local/bin/agy" }), true)
check("codex binary", M.is_app("codex", "codex", { "/opt/homebrew/bin/codex" }), true)
check("cursor-agent binary", M.is_app("cursor-agent", "cursor-agent", { "/Users/me/.local/bin/cursor-agent" }), true)
check("cursor-agent agent wrapper with --use-system-ca and index.js",
  M.is_app("cursor-agent", { name = "agent", argv0 = "agent" },
    { "agent", "--use-system-ca", "/Users/me/.local/share/cursor-agent/versions/2026.05/index.js", "--model", "opus" }), true)
check("cursor-agent node path under cursor-agent",
  M.is_app("cursor-agent", { name = "node", path = "/Users/me/.local/share/cursor-agent/versions/2026.05/node" }, { "agent" }), true)
check("unrelated agent binary is not cursor-agent",
  M.is_app("cursor-agent", { name = "agent" }, { "agent", "--port", "8080" }), false)
check("not claude", M.is_app("claude", "node", { "node", "server.js" }), false)

-- Commands that reopen a chat
local function cmd(pane, accepts) return M.join(M.resume_argv(pane, accepts or new_fx)) end
check("fx keeps real options, drops relaunch internals",
  cmd({ app = "fx", id = "ID1", store = "v2",
        argv = { "fx", "resume", "OLD", "--upgrade-relaunch", "abc123", "--model", "m1", "--fast" } }),
  "fx --model m1 --fast --resume ID1")
check("fx drops --sessions-v2 when unsupported",
  cmd({ app = "fx", id = "ID2", store = "v2", argv = { "fx", "--sessions-v2", "--resume", "ID2" } }),
  "fx --resume ID2")
check("older fx keeps --sessions-v2",
  cmd({ app = "fx", id = "ID3", store = "v2", argv = { "fx" } }, old_fx),
  "fx --sessions-v2 --resume ID3")
check("fx missing dev build falls back to fx",
  cmd({ app = "fx", id = "ID4", argv = { "/nonexistent/zig-out/bin/fx" } }), "fx --resume ID4")
check("fx option=value",
  cmd({ app = "fx", id = "ID5", argv = { "fx", "--effort=high", "-r", "OLD" } }), "fx --effort=high --resume ID5")
check("claude keeps permission mode",
  cmd({ app = "claude", id = uuid,
        argv = { "node", "/usr/local/bin/claude", "--permission-mode", "plan", "--verbose" } }),
  "claude --permission-mode plan --resume " .. uuid)
check("codex resume with model",
  cmd({ app = "codex", id = uuid, argv = { "codex", "-m", "gpt-5", "--full-auto" } }),
  "codex resume -m gpt-5 " .. uuid)
check("codex --yolo kept on resume",
  cmd({ app = "codex", id = uuid, argv = { "codex", "--yolo" } }),
  "codex resume --yolo " .. uuid)
check("pi resume keeps model and thinking, drops old --continue",
  cmd({ app = "pi", id = pi_id, session_file = pi_file,
        argv = { "pi", "-c", "--model", "zhipu/glm-5.3", "--thinking", "max", "--verbose" } }),
  "pi --model zhipu/glm-5.3 --thinking max --verbose --session " .. pi_id)
check("pi custom session file outside ~/.pi/agent/sessions uses path",
  cmd({ app = "pi", id = pi_id, session_file = "/tmp/custom/session_" .. pi_id .. ".jsonl",
        argv = { "pi" } }),
  "pi --session /tmp/custom/session_" .. pi_id .. ".jsonl")
check("agy resume keeps model, effort, mode, sandbox",
  cmd({ app = "agy", id = agy_main,
        argv = { "agy", "-c", "--model", "gemini-4", "--effort", "high", "--mode", "auto", "--sandbox" } }),
  "agy --model gemini-4 --effort high --mode auto --sandbox --conversation " .. agy_main)
check("droid resume keeps --auto and --use-spec, drops bare resume subcmd",
  cmd({ app = "droid", id = droid_id,
        argv = { "droid", "resume", "--auto", "high", "--use-spec" } }),
  "droid --auto high --use-spec --resume " .. droid_id)
check("cursor-agent preserves agent alias and kept options, strips secrets",
  cmd({ app = "cursor-agent", id = cur_id,
        argv = { "agent", "--model", "opus", "--yolo", "--api-key", "secret123",
                 "-H", "Authorization: Bearer tok", "--header=X-Token: abc" } }),
  "agent --model opus --yolo --resume " .. cur_id)
check("cursor-agent missing path preserves basename alias",
  cmd({ app = "cursor-agent", id = cur_id,
        argv = { "/nonexistent/bin/agent", "--plan" } }),
  "agent --plan --resume " .. cur_id)
check("cursor-agent -w with value and without value",
  cmd({ app = "cursor-agent", id = cur_id,
        argv = { "cursor-agent", "-w", "feat-x", "--worktree", "--yolo" } }),
  "cursor-agent -w feat-x --worktree --yolo --resume " .. cur_id)
check("cursor-agent --worktree=val and bare --worktree before resume",
  cmd({ app = "cursor-agent", id = cur_id,
        argv = { "agent", "--worktree=feat-y", "--worktree", "resume", cur_id } }),
  "agent --worktree=feat-y --worktree --resume " .. cur_id)
check("amp resume keeps model, mode, fast and drops old thread args",
  cmd({ app = "amp", id = amp_id2,
        argv = { "amp", "--model", "opus", "-m", "smart", "--fast", "threads", "c", amp_id1 } }),
  "amp --model opus -m smart --fast threads continue " .. amp_id2)
check("devin resume keeps model, permission-mode, sandbox and drops old -r",
  cmd({ app = "devin", id = devin_id1,
        argv = { "devin", "--model", "claude-opus-4", "--permission-mode", "auto", "--sandbox", "-r", "old-slug" } }),
  "devin --model claude-opus-4 --permission-mode auto --sandbox --resume " .. devin_id1)
check("quote spaces", M.join({ "cd", "/a b/it's" }), "cd '/a b/it'\\''s'")

-- Block record from Pi extension (verified by PID, recovers flags hidden by process.title)
local tmp_state = "/tmp/rex-durable-unit-" .. tostring(os.time())
rex.exec({ "mkdir", "-p", tmp_state .. "/blocks" })
local blk = "block:01a1ec5d-test"
local f = assert(io.open(M.block_file(blk, tmp_state), "wb"))
f:write(rex.json.encode({
  block_id = blk, app = "pi", pid = 90000010, id = pi_id, session_file = pi_file,
  argv = { "pi", "--model", "sonnet:high", "--thinking", "max" }, ephemeral = false,
}))
f:close()
local pi_proc = {
  foreground = { pid = 90000010, name = "pi", cwd = "/w" },
  ancestors = { { pid = 90000002, name = "zsh", cwd = "/w" } },
}
local pi_desc = M.describe(pi_proc, {
  ps = { [90000010] = { age = 20, args = "pi" } }, files = {}, now = os.time(), state_dir = tmp_state,
}, blk)
check("pi block record recovers id and CLI flags when ps args only shows pi",
  { pi_desc.kind, pi_desc.app, pi_desc.id, cmd(pi_desc) },
  { "chat", "pi", pi_id, "pi --model sonnet:high --thinking max --session " .. pi_id })
local stale_desc = M.describe({
  foreground = { pid = 90000011, name = "pi", cwd = "/w" },
  ancestors = { { pid = 90000002, name = "zsh", cwd = "/w" } },
}, { ps = { [90000011] = { age = 5, args = "pi" } }, files = {}, now = os.time(), state_dir = tmp_state }, blk)
check("stale block record with mismatched PID is ignored", stale_desc.id, nil)

local cur_blk = "block:01a1ec5d-cursor"
local cf = assert(io.open(M.block_file(cur_blk, tmp_state), "wb"))
cf:write(rex.json.encode({
  block_id = cur_blk, app = "cursor-agent", pid = 90000020, id = cur_id,
  session_file = cur_base .. cur_id .. "/store.db",
}))
cf:close()
local cur_alias_desc = M.describe({
  foreground = { pid = 90000020, name = "agent", cwd = "/w" },
  ancestors = { { pid = 90000002, name = "zsh", cwd = "/w" } },
}, {
  ps = { [90000020] = { age = 10, args = "agent --model opus --api-key sk-secret" } },
  files = {}, now = os.time(), state_dir = tmp_state,
}, cur_blk)
check("agent corroborated by block record strips --api-key and resumes as agent",
  { cur_alias_desc.kind, cur_alias_desc.app, cur_alias_desc.id, cur_alias_desc.argv, cmd(cur_alias_desc) },
  { "chat", "cursor-agent", cur_id, { "agent", "--model", "opus" }, "agent --model opus --resume " .. cur_id })

local cur_wrap_desc = M.describe({
  foreground = { pid = 90000021, name = "agent", cwd = "/w" },
  ancestors = { { pid = 90000002, name = "zsh", cwd = "/w" } },
}, {
  ps = { [90000021] = { age = 10, args = "agent --use-system-ca /opt/cursor-agent/versions/1/index.js --api-key=secret -H Authorization:Bearer --header=X-Auth:tok --workspace /tmp/worker" } },
  files = { [90000021] = { cur_base .. cur_id .. "/store.db" } }, now = os.time(),
})
check("cursor-agent wrapper strips internal args and secrets while --workspace /tmp/worker stays a chat",
  { cur_wrap_desc.kind, cur_wrap_desc.app, cur_wrap_desc.id, cur_wrap_desc.argv },
  { "chat", "cursor-agent", cur_id, { "agent", "--workspace", "/tmp/worker" } })

local cur_print_desc = M.describe({
  foreground = { pid = 90000022, name = "cursor-agent", cwd = "/w" },
  ancestors = { { pid = 90000002, name = "zsh", cwd = "/w" } },
}, {
  ps = { [90000022] = { age = 10, args = "cursor-agent -p hello" } },
  files = {}, now = os.time(),
})
check("cursor-agent -p is treated as non-chat program",
  { cur_print_desc.kind, cur_print_desc.argv }, { "program", { "cursor-agent", "-p", "hello" } })

local cur_worker_desc = M.describe({
  foreground = { pid = 90000023, name = "cursor-agent", cwd = "/w" },
  ancestors = { { pid = 90000002, name = "zsh", cwd = "/w" } },
}, {
  ps = { [90000023] = { age = 10, args = "cursor-agent worker" } },
  files = {}, now = os.time(),
})
check("cursor-agent worker subcommand is treated as non-chat program",
  { cur_worker_desc.kind, cur_worker_desc.argv }, { "program", { "cursor-agent", "worker" } })

local other_agent_desc = M.describe({
  foreground = { pid = 90000024, name = "agent", cwd = "/w" },
  ancestors = { { pid = 90000002, name = "zsh", cwd = "/w" } },
}, {
  ps = { [90000024] = { age = 10, args = "agent --port 8080" } },
  files = {}, now = os.time(),
})
check("unrelated agent binary without corroboration is saved as program",
  { other_agent_desc.kind, other_agent_desc.argv }, { "program", { "agent", "--port", "8080" } })

-- Amp describe
local amp_chat_desc = M.describe({
  foreground = { pid = 90000030, name = "amp", cwd = "/w" },
  ancestors = { { pid = 90000002, name = "zsh", cwd = "/w" } },
}, {
  ps = { [90000030] = { age = 10, args = "amp --model opus --fast" } },
  files = { [90000030] = { amp_log1 } }, now = os.time(),
})
check("describe amp interactive chat from thread log",
  { amp_chat_desc.kind, amp_chat_desc.app, amp_chat_desc.id, cmd(amp_chat_desc) },
  { "chat", "amp", amp_id1, "amp --model opus --fast threads continue " .. amp_id1 })

local amp_threads_cont_desc = M.describe({
  foreground = { pid = 90000031, name = "amp", cwd = "/w" },
  ancestors = { { pid = 90000002, name = "zsh", cwd = "/w" } },
}, {
  ps = { [90000031] = { age = 10, args = "amp threads continue " .. amp_id1 } },
  files = {}, now = os.time(),
})
check("describe amp threads continue is a chat",
  { amp_threads_cont_desc.kind, amp_threads_cont_desc.app, amp_threads_cont_desc.id },
  { "chat", "amp", amp_id1 })

local amp_exec_desc = M.describe({
  foreground = { pid = 90000032, name = "amp", cwd = "/w" },
  ancestors = { { pid = 90000002, name = "zsh", cwd = "/w" } },
}, {
  ps = { [90000032] = { age = 10, args = "amp -x hello" } },
  files = {}, now = os.time(),
})
check("describe amp -x is non-chat program",
  { amp_exec_desc.kind, amp_exec_desc.argv }, { "program", { "amp", "-x", "hello" } })

local amp_bare_threads = M.describe({
  foreground = { pid = 90000033, name = "amp", cwd = "/w" },
  ancestors = { { pid = 90000002, name = "zsh", cwd = "/w" } },
}, {
  ps = { [90000033] = { age = 10, args = "amp threads" } },
  files = {}, now = os.time(),
})
check("describe bare amp threads is non-chat program",
  { amp_bare_threads.kind, amp_bare_threads.argv }, { "program", { "amp", "threads" } })

local amp_threads_list = M.describe({
  foreground = { pid = 90000034, name = "amp", cwd = "/w" },
  ancestors = { { pid = 90000002, name = "zsh", cwd = "/w" } },
}, {
  ps = { [90000034] = { age = 10, args = "amp threads list" } },
  files = {}, now = os.time(),
})
check("describe amp threads list is non-chat program",
  { amp_threads_list.kind, amp_threads_list.argv }, { "program", { "amp", "threads", "list" } })

local amp_mcp_desc = M.describe({
  foreground = { pid = 90000035, name = "amp", cwd = "/w" },
  ancestors = { { pid = 90000002, name = "zsh", cwd = "/w" } },
}, {
  ps = { [90000035] = { age = 10, args = "amp mcp" } },
  files = {}, now = os.time(),
})
check("describe amp mcp subcommand is non-chat program",
  { amp_mcp_desc.kind, amp_mcp_desc.argv }, { "program", { "amp", "mcp" } })

-- Devin describe
local devin_chat_desc = M.describe({
  foreground = { pid = 90000040, name = "devin", cwd = "/w" },
  ancestors = { { pid = 90000002, name = "zsh", cwd = "/w" } },
}, {
  ps = { [90000040] = { age = 10, args = "devin --model claude-opus-4 --sandbox" } },
  files = { [90000041] = { devin_lock1 } },
  children = { [90000040] = { 90000041 } },
  now = os.time(),
})
check("describe devin chat reads session lock from child pid",
  { devin_chat_desc.kind, devin_chat_desc.app, devin_chat_desc.id, cmd(devin_chat_desc) },
  { "chat", "devin", devin_id1, "devin --model claude-opus-4 --sandbox --resume " .. devin_id1 })

local devin_fg_acp_desc = M.describe({
  foreground = { pid = 90000041, name = "devin", cwd = "/w" },
  ancestors = { { pid = 90000040, name = "devin", cwd = "/w" }, { pid = 90000002, name = "zsh", cwd = "/w" } },
}, {
  ps = {
    [90000040] = { age = 10, args = "devin --sandbox" },
    [90000041] = { age = 9, args = "devin acp --process-model=in-process" },
  },
  files = { [90000041] = { devin_lock1 } },
  children = { [90000040] = { 90000041 } },
  now = os.time(),
})
check("describe devin still resolves parent chat when child devin acp is in foreground",
  { devin_fg_acp_desc.kind, devin_fg_acp_desc.app, devin_fg_acp_desc.id },
  { "chat", "devin", devin_id1 })

local devin_print_desc = M.describe({
  foreground = { pid = 90000042, name = "devin", cwd = "/w" },
  ancestors = { { pid = 90000002, name = "zsh", cwd = "/w" } },
}, {
  ps = { [90000042] = { age = 10, args = "devin -p hello" } },
  files = {}, now = os.time(),
})
check("describe devin -p is non-chat program",
  { devin_print_desc.kind, devin_print_desc.argv }, { "program", { "devin", "-p", "hello" } })

local devin_doctor_desc = M.describe({
  foreground = { pid = 90000043, name = "devin", cwd = "/w" },
  ancestors = { { pid = 90000002, name = "zsh", cwd = "/w" } },
}, {
  ps = { [90000043] = { age = 10, args = "devin doctor" } },
  files = {}, now = os.time(),
})
check("describe devin doctor subcommand is non-chat program",
  { devin_doctor_desc.kind, devin_doctor_desc.argv }, { "program", { "devin", "doctor" } })

local devin_resume_sandbox = M.describe({
  foreground = { pid = 90000044, name = "devin", cwd = "/w" },
  ancestors = { { pid = 90000002, name = "zsh", cwd = "/w" } },
}, {
  ps = { [90000044] = { age = 10, args = "devin --resume sandbox" } },
  files = {}, now = os.time(),
})
check("describe devin --resume sandbox stays chat and extracts id",
  { devin_resume_sandbox.kind, devin_resume_sandbox.app, devin_resume_sandbox.id },
  { "chat", "devin", "sandbox" })

local devin_r_cloud = M.describe({
  foreground = { pid = 90000045, name = "devin", cwd = "/w" },
  ancestors = { { pid = 90000002, name = "zsh", cwd = "/w" } },
}, {
  ps = { [90000045] = { age = 10, args = "devin -r cloud" } },
  files = {}, now = os.time(),
})
check("describe devin -r cloud stays chat and extracts id",
  { devin_r_cloud.kind, devin_r_cloud.app, devin_r_cloud.id },
  { "chat", "devin", "cloud" })

rex.exec({ "rm", "-rf", tmp_state })

local sum_snap = { sessions = { { label = "work", windows = {
  { layout = { split = { direction = "horizontal", ratio = 0.5,
    before = { pane = { kind = "chat", app = "pi", id = pi_id } },
    after = { pane = { kind = "chat", app = "agy", id = agy_main } } } } },
  { layout = { pane = { kind = "chat", app = "cursor-agent", id = cur_id } } },
  { layout = { split = { direction = "horizontal", ratio = 0.5,
    before = { pane = { kind = "chat", app = "amp", id = amp_id1 } },
    after = { pane = { kind = "chat", app = "devin", id = devin_id1 } } } } },
} } } }
check("summary lists pi, agy, cursor-agent, amp, and devin", (M.summary(sum_snap)),
  "1 sessions, 3 tabs, 5 chats (1 pi, 1 agy, 1 cursor-agent, 1 amp, 1 devin), 0 other programs")

-- What a tab runs (process IDs above any real pid_max, so /proc never answers)
local proc = {
  foreground = { pid = 90000003, name = "fx", cwd = "/w" },
  ancestors = { { pid = 90000002, name = "zsh", cwd = "/w" }, { pid = 90000001, name = "login" } },
}
local info = {
  ps = { [90000003] = { age = 10, args = "fx --resume ID9" } },
  files = { [90000003] = { HOME .. "/.fx/sessions/v2/ID9/lock" } },
  now = os.time(),
}
local pane = M.describe(proc, info)
check("describe fx chat", { pane.kind, pane.app, pane.id, pane.cwd }, { "chat", "fx", "ID9", "/w" })
local agy_pane = M.describe(
  { foreground = { pid = 90000008, name = "agy", cwd = "/w" },
    ancestors = { { pid = 90000002, name = "zsh", cwd = "/w" } } },
  { ps = { [90000008] = { age = 15, args = "agy --effort high" } },
    files = { [90000008] = { agy_base .. "brain/" .. agy_main } }, now = os.time() })
check("describe agy chat", { agy_pane.kind, agy_pane.app, agy_pane.id, cmd(agy_pane) },
  { "chat", "agy", agy_main, "agy --effort high --conversation " .. agy_main })
pane = M.describe({ foreground = { pid = 90000002, name = "-zsh", cwd = "/w" } }, { ps = {}, files = {}, now = 0 })
check("describe shell", { pane.kind, pane.cwd }, { "shell", "/w" })
pane = M.describe({ foreground = { pid = 90000005, name = "sleep", cwd = "/w" },
                    ancestors = { { pid = 90000002, name = "zsh", cwd = "/w" } } },
                  { ps = { [90000005] = { age = 1, args = "sleep 4242" } }, files = {}, now = 0 })
check("describe program", { pane.kind, pane.argv }, { "program", { "sleep", "4242" } })
pane = M.describe({ foreground = { pid = 90000007, name = "bash", cwd = "/w" },
                    ancestors = { { pid = 90000006, name = "claude", cwd = "/w" }, { pid = 90000002, name = "zsh" } } },
                  { ps = { [90000006] = { age = 1, args = "claude --resume " .. uuid }, [90000007] = { age = 1, args = "bash -c ls" } },
                    files = {}, now = 0 })
check("describe claude running a tool", { pane.kind, pane.app, pane.id }, { "chat", "claude", uuid })

-- Blank sessions
local function shell_session(cwd)
  return { windows = { { layout = { pane = { kind = "shell", cwd = cwd } } } } }
end
check("default session", M.is_default_session(shell_session(HOME)), true)
check("not default elsewhere", M.is_default_session(shell_session("/w")), false)
check("blank server", M.is_blank({ sessions = { shell_session(HOME) } }), true)

-- Matching saved tabs to the tabs Rex restored
local function leaf(p) return { pane = p } end
local saved = { sessions = {
  { session_id = "s1", label = "work", windows = {
    { layout = { split = { direction = "horizontal", ratio = 0.5,
      before = leaf({ block_id = "b1", kind = "chat", app = "fx", id = "A", store = "v2", argv = { "fx" }, cwd = "/w" }),
      after = leaf({ block_id = "b2", kind = "program", argv = { "sleep", "4242" }, cwd = "/w" }) } } },
    { layout = leaf({ block_id = "b3", kind = "chat", app = "fx", id = "B", store = "v2", argv = { "fx" }, cwd = "/w" }) },
    { layout = leaf({ block_id = "b4", kind = "chat", app = "fx", id = "C", store = "v2", argv = { "fx" }, cwd = "/w" }) },
    { layout = leaf({ block_id = "b5", kind = "chat", app = "agy", id = agy_main, argv = { "agy" }, cwd = "/other" }) },
    { layout = { split = { direction = "horizontal", ratio = 0.5,
      before = leaf({ block_id = "b6", kind = "chat", app = "amp", id = amp_id1, argv = { "amp", "--fast" }, cwd = "/w" }),
      after = leaf({ block_id = "b7", kind = "chat", app = "devin", id = devin_id1, argv = { "devin", "--sandbox" }, cwd = "/w" }) } } },
  } },
  { session_id = "gone", label = "renamed-elsewhere", windows = {
    { layout = leaf({ block_id = "x1", kind = "chat", app = "pi", id = pi_id, argv = { "pi" }, cwd = "/w" }) },
  } },
} }
local live = { sessions = {
  { session_id = "s1", label = "work", windows = {
    { layout = { split = { direction = "horizontal", ratio = 0.5,
      before = leaf({ block_id = "b1", kind = "shell", cwd = "/w" }),
      after = leaf({ block_id = "b2", kind = "shell", cwd = "/w" }) } } },
    { layout = leaf({ block_id = "b3", kind = "program", argv = { "vim" }, cwd = "/w" }) },
    { layout = leaf({ block_id = "b4", kind = "shell", cwd = "/w" }) },
    { layout = leaf({ block_id = "b5", kind = "shell", cwd = "/w" }) },
    { layout = { split = { direction = "horizontal", ratio = 0.5,
      before = leaf({ block_id = "b6", kind = "shell", cwd = "/w" }),
      after = leaf({ block_id = "b7", kind = "shell", cwd = "/w" }) } } },
  } },
  { session_id = "new-id", label = "renamed-elsewhere", windows = {
    { layout = leaf({ block_id = "y1", kind = "shell", cwd = "/w" }) },
  } },
} }
local opts = { dir_exists = function() return true end }
local function plan(open, extra)
  for k, v in pairs(extra or {}) do opts[k] = v end
  local writes, notes = M.plan_reopen(saved, live, open or {}, opts)
  local out = {}
  for _, w in ipairs(writes) do out[#out + 1] = w.block_id .. "=" .. w.data end
  return out, notes
end
local real_exec = rex.exec
rex.exec = function(argv, o)
  if argv[2] == "--help" then return { ok = true, code = 0, stdout = "-r, --resume [last|<id>]", stderr = "" } end
  return real_exec(argv, o)
end
local writes, notes = plan({ ["fx:C"] = true })
check("reopen plan", writes, {
  "b1=fx --resume A\n",
  "b2=sleep 4242",
  "b5=cd /other && agy --conversation " .. agy_main .. "\n",
  "b6=amp --fast threads continue " .. amp_id1 .. "\n",
  "b7=devin --sandbox --resume " .. devin_id1 .. "\n",
  "y1=pi --session " .. pi_id .. "\n",
})
check("reopen notes", notes, {
  "work tab 2: the tab is busy, left alone",
  "work tab 3: fx chat C is already open",
})
writes = plan({}, { programs = false })
check("programs=false only reopens chats", #writes, 6)
live.sessions[1].windows[1].layout.split.before.pane = { block_id = "b1", kind = "chat", app = "fx", id = "A" }
writes = plan({}, { programs = true })
check("a chat already in its tab is left alone", writes[1], "b2=sleep 4242")
live.sessions[1].windows[1].layout.split.after.pane = { block_id = "b2", kind = "program", argv = { "sleep", "4242" } }
writes, notes = plan({})
check("a program still running in its tab is left alone quietly",
  { writes[1], notes }, { "b4=fx --resume C\n", { "work tab 2: the tab is busy, left alone" } })
rex.exec = real_exec

-- Closed-tab diffing, pruning, and tab order restoration
local function make_snap(instance, sessions)
  return { server = { instance_id = instance }, sessions = sessions }
end
local function win(wid, pane_or_layout, label)
  local layout = pane_or_layout.split and pane_or_layout or { pane = pane_or_layout }
  return { window_id = wid, label = label, layout = layout }
end

local base_snap = make_snap("inst-1", {
  { session_id = "s1", label = "work", windows = {
    win("w1", { block_id = "b1", kind = "chat", app = "fx", id = "FX1", cwd = "/w" }),
    win("w2", { block_id = "b2", kind = "chat", app = "claude", id = uuid, cwd = "/w" }, "claude-tab"),
    win("w3", { block_id = "b3", kind = "chat", app = "pi", id = pi_id, cwd = "/w" }),
  } },
  { session_id = "s2", label = "side", windows = {
    win("w4", { block_id = "b4", kind = "chat", app = "agy", id = agy_main, cwd = "/w" }),
  } },
})

local one_tab_closed = make_snap("inst-1", {
  { session_id = "s1", label = "work", windows = {
    win("w1", { block_id = "b1", kind = "chat", app = "fx", id = "FX1", cwd = "/w" }),
    win("w3", { block_id = "b3", kind = "chat", app = "pi", id = pi_id, cwd = "/w" }),
  } },
  { session_id = "s2", label = "side", windows = {
    win("w4", { block_id = "b4", kind = "chat", app = "agy", id = agy_main, cwd = "/w" }),
  } },
})
local d_one = M.diff_closed(base_snap, one_tab_closed, 1000)
check("diff_closed: single closed tab records window, index, order, and chat id",
  { #d_one, d_one[1].kind, d_one[1].session_id, d_one[1].window_id, d_one[1].window_index,
    d_one[1].window_order, d_one[1].window.layout.pane.id },
  { 1, "window", "s1", "w2", 2, { "w1", "w2", "w3" }, uuid })

local whole_session_closed = make_snap("inst-1", {
  { session_id = "s1", label = "work", windows = {
    win("w1", { block_id = "b1", kind = "chat", app = "fx", id = "FX1", cwd = "/w" }),
    win("w2", { block_id = "b2", kind = "chat", app = "claude", id = uuid, cwd = "/w" }, "claude-tab"),
    win("w3", { block_id = "b3", kind = "chat", app = "pi", id = pi_id, cwd = "/w" }),
  } },
})
local d_sess = M.diff_closed(base_snap, whole_session_closed, 1000)
check("diff_closed: closing entire session records kind=session with its windows",
  { #d_sess, d_sess[1].kind, d_sess[1].session_id, d_sess[1].session_label, #d_sess[1].session.windows,
    d_sess[1].session.windows[1].layout.pane.id },
  { 1, "session", "s2", "side", 1, agy_main })

local restarted = make_snap("inst-2", {
  { session_id = "s1", label = "work", windows = {
    win("w1", { block_id = "b1", kind = "chat", app = "fx", id = "FX1", cwd = "/w" }),
  } },
})
check("diff_closed: different server instance records nothing", #M.diff_closed(base_snap, restarted, 1000), 0)
check("diff_closed: nil before records nothing", #M.diff_closed(nil, one_tab_closed, 1000), 0)

local all_gone = make_snap("inst-1", {})
check("diff_closed: all tabs disappearing at once records nothing (server exit guard)",
  #M.diff_closed(base_snap, all_gone, 1000), 0)

local big_before = make_snap("inst-1", {
  { session_id = "s1", label = "work", windows = {
    win("w1", { block_id = "b1", kind = "chat", app = "fx", id = "C1", cwd = "/w" }),
    win("w2", { block_id = "b2", kind = "chat", app = "fx", id = "C2", cwd = "/w" }),
    win("w3", { block_id = "b3", kind = "chat", app = "fx", id = "C3", cwd = "/w" }),
    win("w4", { block_id = "b4", kind = "chat", app = "fx", id = "C4", cwd = "/w" }),
    win("w5", { block_id = "b5", kind = "chat", app = "fx", id = "C5", cwd = "/w" }),
  } },
})
local big_after = make_snap("inst-1", {
  { session_id = "s1", label = "work", windows = {
    win("w1", { block_id = "b1", kind = "chat", app = "fx", id = "C1", cwd = "/w" }),
  } },
})
local d_big = M.diff_closed(big_before, big_after, 1000)
check("diff_closed: big_drop still pushes all closed tabs",
  { M.big_drop(big_before, big_after), #d_big, d_big[1].window_id, d_big[4].window_id },
  { true, 4, "w2", "w5" })

local multi_closed = make_snap("inst-1", {
  { session_id = "s1", label = "work", windows = {
    win("w3", { block_id = "b3", kind = "chat", app = "pi", id = pi_id, cwd = "/w" }),
  } },
  { session_id = "s2", label = "side", windows = {
    win("w4", { block_id = "b4", kind = "chat", app = "agy", id = agy_main, cwd = "/w" }),
  } },
})
local d_multi = M.diff_closed(base_snap, multi_closed, 1000)
check("diff_closed: simultaneous close records all vanished tabs in order",
  { #d_multi, d_multi[1].window_id, d_multi[2].window_id }, { 2, "w1", "w2" })

check("insert_window_order: restores middle tab to original slot",
  M.insert_window_order({ "w1", "w3", "w2_new" }, "w2_new", { "w1", "w2", "w3" }, "w2", 2),
  { "w1", "w2_new", "w3" })
check("insert_window_order: restores two simultaneously closed leading tabs in order",
  M.insert_window_order({ "w2_new", "w3", "w1_new" }, "w1_new", { "w1", "w2", "w3" }, "w1", 1),
  { "w1_new", "w2_new", "w3" })
check("insert_window_order: respects prepended new tab when restoring middle tab",
  M.insert_window_order({ "w0", "w1", "w3", "w2_new" }, "w2_new", { "w1", "w2", "w3" }, "w2", 2),
  { "w0", "w1", "w2_new", "w3" })

local stack = {}
for i = 1, 25 do
  stack[i] = { kind = "window", window_id = "w" .. i, closed_ts = 100000 + i }
end
stack[1].closed_ts = 100 -- expired (> 24h before 100100)
local pruned = M.prune_closed_tabs(stack, 100100, 20, 86400)
check("prune_closed_tabs: caps to 20 newest and drops expired entries",
  { #pruned, pruned[1].window_id, pruned[20].window_id }, { 20, "w6", "w25" })
local all_old = { { kind = "window", window_id = "old", closed_ts = 1000 } }
check("prune_closed_tabs: drops entries older than 24h", #M.prune_closed_tabs(all_old, 1000 + 86401, 20, 86400), 0)

local moved_pane = make_snap("inst-1", {
  { session_id = "s1", label = "work", windows = {
    win("w1", { split = { direction = "horizontal", ratio = 0.5,
      before = leaf({ block_id = "b1", kind = "chat", app = "fx", id = "FX1", cwd = "/w" }),
      after = leaf({ block_id = "b2", kind = "chat", app = "claude", id = uuid, cwd = "/w" }) } }),
    win("w3", { block_id = "b3", kind = "chat", app = "pi", id = pi_id, cwd = "/w" }),
  } },
  { session_id = "s2", label = "side", windows = {
    win("w4", { block_id = "b4", kind = "chat", app = "agy", id = agy_main, cwd = "/w" }),
  } },
})
check("diff_closed: moving a tab's pane into another tab is not recorded as closed",
  #M.diff_closed(base_snap, moved_pane, 1000), 0)

local lock_dir = "/tmp/rex-durable-lock-unit-" .. tostring(os.time())
rex.exec({ "mkdir", "-p", lock_dir })
local stack_file = lock_dir .. "/closed_tabs.json"
M.append_closed_tabs({
  { kind = "window", window_id = "w1", closed_ts = 1000 },
  { kind = "window", window_id = "w2", closed_ts = 1001 },
}, 1002, stack_file)
local popped1, rem1 = M.pop_closed_tab(1002, stack_file)
check("pop_closed_tab: removes top entry immediately", { popped1.window_id, rem1 }, { "w2", 1 })
-- Simulate watcher appending a newly closed tab while restore is in flight, then restore failing
M.append_closed_tabs({ { kind = "window", window_id = "w3", closed_ts = 1003 } }, 1003, stack_file)
local count_after_push = M.push_closed_tab(popped1, 1004, stack_file)
check("push_closed_tab: restores failed entry without clobbering concurrent appends", count_after_push, 3)
local p_top = M.pop_closed_tab(1004, stack_file)
local p_mid = M.pop_closed_tab(1004, stack_file)
local p_bot = M.pop_closed_tab(1004, stack_file)
local p_empty, rem_empty = M.pop_closed_tab(1004, stack_file)
check("pop_closed_tab: sequential pops drain stack cleanly",
  { p_top.window_id, p_mid.window_id, p_bot.window_id, p_empty, rem_empty },
  { "w2", "w3", "w1", nil, 0 })

-- Lock timeout errors instead of proceeding unlocked, and leaves existing stack untouched
M.append_closed_tabs({ { kind = "window", window_id = "w_locked", closed_ts = os.time() } }, os.time(), stack_file)
rex.exec({ "mkdir", stack_file .. ".lock" })
local ts_f = assert(io.open(stack_file .. ".lock/ts", "wb"))
ts_f:write(tostring(os.time()))
ts_f:close()
local lock_ok, lock_err = pcall(M.pop_closed_tab, os.time(), stack_file, 0)
check("pop_closed_tab: errors when lock cannot be acquired in time",
  { lock_ok, tostring(lock_err):find("timed out waiting for closed_tabs lock", 1, true) ~= nil },
  { false, true })
rex.exec({ "rm", "-rf", stack_file .. ".lock" })
local after_unlock = M.pop_closed_tab(os.time(), stack_file, 0)
check("pop_closed_tab: stack intact after failed lock attempt", after_unlock.window_id, "w_locked")
rex.exec({ "rm", "-rf", lock_dir })

-- refresh_closed: a chat saved as "conversation unknown" is resolved again when its tab closes
local function unknown_pane(bid, cwd)
  return { kind = "program", argv = { "codex" }, block_id = bid, cwd = cwd,
           note = "conversation unknown", pending_app = "codex", started_at = 100 }
end
local function closed_win(p) return { kind = "window", window = { layout = { pane = p } } } end
local function live_snap(panes)
  local layout
  for _, p in ipairs(panes) do
    layout = layout and { split = { before = layout, after = { pane = p } } } or { pane = p }
  end
  return { sessions = { { windows = layout and { { layout = layout } } or {} } } }
end
local asked = {}
local function late(p) asked[#asked + 1] = p; return "CODEX1", "/f/rollout-CODEX1.jsonl" end

local rc = M.refresh_closed({ closed_win(unknown_pane("b1", "/w")) }, live_snap({}), late)
local rp = rc[1].window.layout.pane
check("refresh_closed: upgrades unknown codex pane to a resumable chat",
  { rp.kind, rp.app, rp.id, rp.session_file, rp.note, rp.pending_app, asked[1].started_at },
  { "chat", "codex", "CODEX1", "/f/rollout-CODEX1.jsonl", nil, nil, 100 })
check("refresh_closed: upgraded pane resumes with codex resume <id>", M.resume_argv(rp), { "codex", "resume", "CODEX1" })

rc = M.refresh_closed({ closed_win(unknown_pane("b1", "/w")) },
  live_snap({ unknown_pane("b2", "/w") }), late)
check("refresh_closed: skips when another unknown codex is still live in the same folder",
  rc[1].window.layout.pane.kind, "program")

rc = M.refresh_closed({ closed_win(unknown_pane("b1", "/w")) },
  live_snap({ { kind = "chat", app = "codex", id = "CODEX1", cwd = "/w" } }), late)
check("refresh_closed: never claims a session a live pane already owns",
  rc[1].window.layout.pane.kind, "program")

rc = M.refresh_closed({ closed_win(unknown_pane("b1", "/w")), closed_win(unknown_pane("b3", "/w")) },
  live_snap({}), late)
check("refresh_closed: skips two closed unknown panes sharing app and folder",
  { rc[1].window.layout.pane.kind, rc[2].window.layout.pane.kind }, { "program", "program" })

rc = M.refresh_closed({ closed_win(unknown_pane("b1", "/w")) }, live_snap({}), late,
  { closed_win({ kind = "chat", app = "codex", id = "CODEX1", cwd = "/w" }) })
check("refresh_closed: never claims a session already on the undo stack",
  rc[1].window.layout.pane.kind, "program")

rc = M.refresh_closed({ closed_win(unknown_pane("b1", "/w")) },
  live_snap({ { kind = "chat", app = "claude", id = "CODEX1", cwd = "/other" } }), late)
check("refresh_closed: the same id under another app doesn't block the claim",
  rc[1].window.layout.pane.id, "CODEX1")

rc = M.refresh_closed({ closed_win(unknown_pane("b1", "/w")) }, live_snap({}), function() return nil end)
check("refresh_closed: leaves pane unchanged when no session file exists yet",
  { rc[1].window.layout.pane.kind, rc[1].window.layout.pane.pending_app }, { "program", "codex" })

rc = M.refresh_closed({ { kind = "session", session = { windows = { { layout = { pane = unknown_pane("b1", "/w") } } } } } },
  live_snap({}), late)
check("refresh_closed: also upgrades panes inside a closed session",
  rc[1].session.windows[1].layout.pane.id, "CODEX1")

rc = M.refresh_closed({ closed_win(unknown_pane("b1", "/w")) },
  live_snap({ { kind = "chat", app = "codex", id = "CODEX1", cwd = "/w" } }),
  function(_, claimed)
    if not claimed["codex:CODEX1"] then return "CODEX1", "/f/rollout-CODEX1.jsonl" end
    return "CODEX2", "/f/rollout-CODEX2.jsonl"
  end)
check("refresh_closed: passes claimed map to resolver so claimed rollout is skipped for unclaimed one",
  { rc[1].window.layout.pane.kind, rc[1].window.layout.pane.id, rc[1].window.layout.pane.session_file },
  { "chat", "CODEX2", "/f/rollout-CODEX2.jsonl" })

check("is_background_holder: codex app-server daemon holds rollouts for exited chats",
  { M.is_background_holder("/Users/me/.codex/packages/app-server-daemon/releases/0.171.0/bin/codex app-server --listen unix:// --managed-daemon"),
    M.is_background_holder("codex resume 01a1fc80-fd6e-75d2-95da-a87ee582a601"),
    M.is_background_holder("codex"), M.is_background_holder(nil) },
  { true, false, false, false })

check("parse_proc_fds: groups /proc fd links by pid, keeping spaces in paths",
  M.parse_proc_fds("/proc/12/fd\t/h/.codex/sessions/a b.jsonl\n/proc/7/fd\t/x\n/proc/12/fd\t/y\njunk\n"),
  { [7] = { "/x" }, [12] = { "/h/.codex/sessions/a b.jsonl", "/y" } })

print(string.format("%d passed, %d failed", stats.passed, stats.failed))
if stats.failed > 0 then rex.stop(1) end
