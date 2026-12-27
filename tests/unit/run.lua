-- Unit tests for tailnet.lua's pure logic. They run in a stock Lua 5.1 or
-- LuaJIT, outside Rex, with a stub `rex` global:
--
--   lua5.1 tests/unit/run.lua      (or luajit tests/unit/run.lua)
--
-- Run from the repository root. Everything that draws, runs commands or calls
-- the Rex API is covered by tests/integration instead, against a real server.

local ROOT = (arg and arg[0] or "tests/unit/run.lua"):gsub("tests/unit/run%.lua$", "")
if ROOT == "" then ROOT = "./" end

local stub = dofile(ROOT .. "tests/unit/stub.lua")
local json_decode, utf8_len, declared = stub.json_decode, stub.utf8_len, stub.declared
local mod = dofile(ROOT .. "tailnet.lua")
local T = mod._internal

------------------------------------------------------------------------------
-- A tiny test runner.

local tests, failures = {}, 0
local function test(name, fn) tests[#tests + 1] = { name = name, fn = fn } end
local function eq(got, want, what)
  if got ~= want then
    error(("%s: got %s, want %s"):format(what or "value", tostring(got), tostring(want)), 2)
  end
end
local function ok(cond, what) if not cond then error(what or "expected true", 2) end end

local function read(path)
  local f = assert(io.open(path, "r")); local s = f:read("*a"); f:close(); return s
end
local FIXTURE = json_decode(read(ROOT .. "tests/fixtures/status.json"))

local function new_self(options)
  local self = { state = { show_offline = true }, cache = {}, options = options or {} }
  self.redraw = function() end
  return self
end

local function fixture_self(options)
  local self = new_self(options)
  T.build_peers(self, FIXTURE)
  return self
end

local function names(rows)
  local out = {}
  for _, r in ipairs(rows) do out[#out + 1] = r.name end
  return table.concat(out, ",")
end

local function by_name(self, name)
  for _, r in ipairs(self.cache.peers) do if r.name == name then return r end end
  error("no peer " .. name)
end

------------------------------------------------------------------------------
-- Tests.

test("module declares exactly one block type, with the expected flavor", function()
  eq(#declared, 1, "block types")
  eq(declared[1].name, "io.github.rosskukulinski.tailnet.peers", "flavor")
  eq(mod.flavor, declared[1].name, "returned flavor")
  ok(type(declared[1].draw) == "function", "draw")
  ok(type(declared[1].create) == "function", "create")
  ok(type(declared[1].on.mouse) == "function", "on.mouse")
end)

test("every key and button runs a known action", function()
  for key, fn in pairs(declared[1].keys) do ok(type(fn) == "function", "key " .. key) end
  for _, b in ipairs(T.BUTTONS) do ok(T.ACTIONS[b.action], "button action " .. b.action) end
end)

test("short_name takes the first label and drops the trailing dot", function()
  eq(T.short_name("studio.fixture.ts.net."), "studio")
  eq(T.short_name("studio"), "studio")
  eq(T.short_name(""), "")
end)

test("human_bytes", function()
  eq(T.human_bytes(0), "0B")
  eq(T.human_bytes(512), "512B")
  eq(T.human_bytes(2048), "2.0K")
  eq(T.human_bytes(7340032), "7.0M")
  eq(T.human_bytes(nil), "0B")
end)

test("ago picks a unit", function()
  eq(T.ago(5), "5s")
  eq(T.ago(600), "10m")
  eq(T.ago(7200), "2h")
  eq(T.ago(3 * 86400), "3d")
  eq(T.ago(-1), "")
  eq(T.ago(nil), "")
end)

test("sparkline scales to the largest sample and keeps the last `width`", function()
  eq(T.sparkline({}, 8), "")
  eq(T.sparkline({ 0, 0 }, 8), "  ")
  eq(T.sparkline({ 1, 8 }, 8), "▁█")
  eq(utf8_len(T.sparkline({ 1, 2, 3, 4, 5, 6, 7, 8, 9, 10 }, 8)), 8, "width")
end)

test("endpoint_host strips scheme, user, port, path and brackets", function()
  eq(T.endpoint_host("studio.fixture.ts.net"), "studio.fixture.ts.net")
  eq(T.endpoint_host("https://Studio.fixture.ts.net/"), "studio.fixture.ts.net")
  eq(T.endpoint_host("ssh://ross@nas:2222"), "nas")
  eq(T.endpoint_host("tailnet://100.64.0.14:7297"), "100.64.0.14")
  eq(T.endpoint_host("ssh://[fd7a::1]:22"), "fd7a::1")
  eq(T.endpoint_host("unix:///tmp/rex.sock"), "")
end)

test("endpoint_host keeps all of a bare IPv6 address", function()
  eq(T.endpoint_host("fd7a:115c:a1e0::13"), "fd7a:115c:a1e0::13")
  eq(T.endpoint_host("ssh://ross@fd7a:115c:a1e0::13/"), "fd7a:115c:a1e0::13")
  eq(T.endpoint_host("::1"), "::1")
  eq(T.endpoint_host("[fd7a:115c:a1e0::13]"), "fd7a:115c:a1e0::13")
  eq(T.endpoint_host("[fd7a:115c:a1e0::13]:7297"), "fd7a:115c:a1e0::13")
end)

test("path_of: direct, peer relay, DERP relay, idle, offline", function()
  eq((T.path_of({ Online = true, CurAddr = "1.2.3.4:41641" })), "direct")
  eq((T.path_of({ Online = true, CurAddr = "", PeerRelay = "x" })), "peer relay")
  eq((T.path_of({ Online = true, Active = true, Relay = "sea" })), "relay sea")
  eq((T.path_of({ Online = true, Active = false, Relay = "sea" })), "idle")
  eq((T.path_of({ Online = false })), "offline")
end)

test("build_peers keeps devices and leaves out sharee and Mullvad nodes", function()
  local self = fixture_self()
  eq(#self.cache.peers, 8, "devices")
  eq(self.cache.tailnet, "example.com", "tailnet name")
  local seen = {}
  for _, r in ipairs(self.cache.peers) do seen[r.name] = r end
  ok(not seen["funnel-ingress-node"], "sharee node hidden")
  ok(not seen["us-sea-wg-001"], "mullvad hidden")
  ok(seen.runner and seen.runner.self, "self present")
  eq(seen.nas.owner, "tag:server", "tagged owner")
  eq(seen.studio.owner, "alice", "user owner")
  ok(seen.studio.ssh, "Tailscale SSH")
  ok(seen.nas.exit_option, "exit node option")
  eq(seen["bob-laptop"].last_seen, rex.time.parse("2026-12-20T12:00:00Z"), "last seen")
  eq(seen.studio.last_seen, nil, "online peers have no last seen")
end)

test("build_peers shows Mullvad nodes with {mullvad = true}", function()
  local self = fixture_self({ mullvad = true })
  eq(#self.cache.peers, 9, "devices")
end)

test("build_peers records traffic deltas across refreshes", function()
  local self = fixture_self()
  local before = by_name(self, "studio")
  eq(#before.hist, 0, "no history on the first read")
  FIXTURE.Peer["nodekey:studio"].RxBytes = FIXTURE.Peer["nodekey:studio"].RxBytes + 1000
  T.build_peers(self, FIXTURE)
  FIXTURE.Peer["nodekey:studio"].RxBytes = FIXTURE.Peer["nodekey:studio"].RxBytes - 1000
  local after = by_name(self, "studio")
  eq(#after.hist, 1, "one sample")
  eq(after.hist[1], 1000, "delta")
end)

test("backend_message explains each state that isn't running", function()
  eq(T.backend_message("Running"), nil, "Running")
  eq(T.backend_message(nil), nil, "missing")
  eq(T.backend_message(""), nil, "empty")
  eq(T.backend_message("NeedsLogin"), "Tailscale is logged out (NeedsLogin). Run `tailscale up` on this machine.")
  eq(T.backend_message("Stopped"), "Tailscale is stopped (Stopped). Run `tailscale up` on this machine.")
  eq(T.backend_message("Starting"), "Tailscale is starting (Starting).")
  eq(T.backend_message("NeedsMachineAuth"),
    "This device needs an admin's approval to join the tailnet (NeedsMachineAuth).")
  eq(T.backend_message("InUseOtherUser"), "Tailscale isn't ready (InUseOtherUser).", "unknown")
end)

test("this device is online only when the backend runs or gives no state", function()
  -- Self.Online is the opposite of what's expected, to show the state decides.
  local function self_row(state, online)
    local self = new_self()
    self.state.show_offline = false
    T.build_peers(self, { BackendState = state, Self = { HostName = "runner", Online = online } })
    eq(names(T.visible(self)), "runner", "this device stays listed")
    return by_name(self, "runner")
  end
  eq(self_row("Running", false).online, true, "Running")
  eq(self_row(nil, false).online, true, "missing")
  for _, state in ipairs({ "NeedsLogin", "Stopped", "Starting", "NeedsMachineAuth", "InUseOtherUser" }) do
    eq(self_row(state, true).online, false, state)
  end
end)

test("visible sorts self, then online by name, then offline by recency", function()
  local self = fixture_self()
  eq(names(T.visible(self)), "runner,build-01,edge,nas,studio,studio-rex,bob-laptop,old-ipad")
end)

test("visible filters by name, OS, owner, tag and address", function()
  local self = fixture_self()
  self.state.filter = "studio"; eq(names(T.visible(self)), "studio,studio-rex")
  self.state.filter = "WINDOWS"; eq(names(T.visible(self)), "bob-laptop")
  self.state.filter = "tag:ci"; eq(names(T.visible(self)), "build-01")
  self.state.filter = "100.64.0.14"; eq(names(T.visible(self)), "nas")
  self.state.filter = "bob"; eq(names(T.visible(self)), "bob-laptop,old-ipad")
  self.state.filter = "nothing-matches"; eq(names(T.visible(self)), "")
end)

test("visible hides offline devices and shows only Rex servers when asked", function()
  local self = fixture_self()
  self.state.show_offline = false
  eq(names(T.visible(self)), "runner,build-01,edge,nas,studio,studio-rex")
  self.state.show_offline = true
  self.state.rex_only = true
  self.cache.rex_probe = { ["studio-rex.fixture.ts.net"] = "rex" }
  eq(names(T.visible(self)), "studio-rex")
end)

test("host_for matches a host by MagicDNS name, short name, address or label", function()
  local self = fixture_self()
  local studio, nas, build = by_name(self, "studio"), by_name(self, "nas"), by_name(self, "build-01")
  self.cache.hosts = { { id = "h1", label = "big-mac", endpoints = { "studio.fixture.ts.net" } } }
  eq(T.host_for(self, studio).id, "h1", "MagicDNS name")
  self.cache.hosts = { { id = "h2", label = "storage", endpoints = { "ssh://ross@nas" } } }
  eq(T.host_for(self, nas).id, "h2", "short name in an ssh URL")
  self.cache.hosts = { { id = "h3", label = "x", endpoints = { "tailnet://100.64.0.15:7297" } } }
  eq(T.host_for(self, build).id, "h3", "address")
  self.cache.hosts = { { id = "h6", label = "x", endpoints = { "fd7a:115c:a1e0::12" } } }
  eq(T.host_for(self, studio).id, "h6", "bare IPv6 address")
  self.cache.hosts = { { id = "h4", label = "Build-01", endpoints = { "unix:///tmp/rex.sock" } } }
  eq(T.host_for(self, build).id, "h4", "label")
  self.cache.hosts = { { id = "h5", label = "other", endpoints = { "elsewhere.example.com" } } }
  eq(T.host_for(self, build), nil, "no match")
end)

test("host_for doesn't match a device with no MagicDNS name to a Unix socket", function()
  local self = new_self()
  T.build_peers(self, { Peer = { p = { HostName = "odd", DNSName = "", Online = true } } })
  self.cache.hosts = { { id = "h1", label = "other", endpoints = { "unix:///tmp/rex.sock" } } }
  eq(T.host_for(self, by_name(self, "odd")), nil)
end)

test("rex_of prefers this server, then a host, then the probe, then SSH", function()
  local self = fixture_self()
  local r = by_name(self, "studio-rex")
  eq((T.rex_of(self, r)), "", "nothing known")
  self.cache.rex_verified = { ["studio-rex"] = { ok = true } }
  eq((T.rex_of(self, r)), "rex (ssh)", "ssh")
  self.cache.rex_probe = { ["studio-rex.fixture.ts.net"] = "rex" }
  eq((T.rex_of(self, r)), "rex", "probe")
  self.cache.hosts = { { id = "h", label = "sr", endpoints = { "studio-rex.fixture.ts.net" } } }
  eq((T.rex_of(self, r)), "★ sr", "host")
  self.cache.server_dns = "studio-rex.fixture.ts.net"
  eq((T.rex_of(self, r)), "this server", "this server")
end)

test("move and selected clamp to the visible rows and follow the device", function()
  local self = fixture_self()
  local r = T.selected(self)
  eq(r.name, "runner", "first row by default")
  T.move(self, 2); eq(T.selected(self).name, "edge")
  T.move(self, 100); eq(T.selected(self).name, "old-ipad", "clamped at the end")
  T.move(self, -100); eq(T.selected(self).name, "runner", "clamped at the start")
  T.move(self, 4) -- studio
  self.state.filter = "studio"
  eq(T.selected(self).name, "studio", "selection survives a filter that keeps it")
  self.state.filter = "nas"
  eq(T.selected(self).name, "nas", "falls back to the first row")
end)

-- Runs an action on the only peer, and returns what it asked Rex to run.
local function run_action(action, peer)
  local self = new_self()
  T.build_peers(self, { Peer = { p = peer } })
  self.cache.rex = "/bin/rex"
  local first = #stub.calls + 1
  T.ACTIONS[action](self)
  return self, stub.calls[first]
end

test("ssh opens a split that runs ssh with the device's name", function()
  local _, call = run_action("ssh", { HostName = "x", DNSName = "nas.fixture.ts.net.", Online = true })
  eq(call.fn, "new_split")
  eq(table.concat(call.arg.layout.options.command, " "), "ssh nas")
end)

test("a device name that ssh would read as an option is refused", function()
  for _, action in ipairs({ "ssh", "rex", "add" }) do
    local self, call = run_action(action, { HostName = "-oProxyCommand=x", DNSName = "", Online = true })
    eq(call, nil, action .. " runs nothing")
    ok(self.cache.flash.text:find("starts with -", 1, true), action .. " says why")
  end
end)

test("layout_buttons fits every width, and wraps on a phone", function()
  local self = new_self()
  for width = 30, 140 do
    local rows = T.layout_buttons(self, width)
    local count = 0
    for _, row in ipairs(rows) do
      for _, c in ipairs(row) do
        count = count + 1
        ok(c.x1 >= 1 and c.x2 <= width, ("button %s overflows at width %d"):format(c.b.label, width))
        eq(c.x2 - c.x1 + 1, utf8_len(c.text), "hit box matches the text")
      end
      for i = 2, #row do ok(row[i].x1 > row[i - 1].x2, "buttons overlap at width " .. width) end
    end
    eq(count, #T.BUTTONS, "all buttons at width " .. width)
  end
  eq(#T.layout_buttons(self, 46), 2, "two rows on a phone")
  eq(#T.layout_buttons(self, 104), 1, "one row on a laptop")
  ok(T.layout_buttons(self, 104)[1][1].text:find("⏎", 1, true), "key hints when wide")
  ok(not T.layout_buttons(self, 46)[1][1].text:find("⏎", 1, true), "no key hints when narrow")
end)

test("demo data builds and has a Rex server", function()
  local self = new_self({ demo = true })
  T.build_peers(self, T.demo_status())
  ok(#self.cache.peers >= 8, "demo devices")
  local ips = {}
  for _, r in ipairs(self.cache.peers) do
    ok(not ips[r.ips[1]], "unique demo address " .. tostring(r.ips[1]))
    ips[r.ips[1]] = true
  end
end)

------------------------------------------------------------------------------

for _, t in ipairs(tests) do
  local passed, err = pcall(t.fn)
  if passed then io.write("ok     ", t.name, "\n")
  else failures = failures + 1; io.write("FAIL   ", t.name, "\n       ", tostring(err), "\n") end
end
io.write(("\n%d tests, %d failed\n"):format(#tests, failures))
os.exit(failures == 0 and 0 or 1)
