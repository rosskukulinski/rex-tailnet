-- Unit tests for tailnet.lua's pure logic. They run in a stock Lua 5.1 or
-- LuaJIT, outside Rex, with a stub `rex` global:
--
--   lua5.1 tests/unit/run.lua      (or luajit tests/unit/run.lua)
--
-- Run from the repository root. Everything that draws, runs commands or calls
-- the Rex API is covered by tests/integration instead, against a real server.

local ROOT = (arg and arg[0] or "tests/unit/run.lua"):gsub("tests/unit/run%.lua$", "")
if ROOT == "" then ROOT = "./" end

------------------------------------------------------------------------------
-- A small JSON decoder, enough for the fixture.

local function json_decode(str)
  local pos = 1
  local function ws() pos = str:find("[^%s]", pos) or #str + 1 end
  local value
  local function err(msg) error(("json: %s at %d"):format(msg, pos)) end
  local function str_lit()
    local out, i = {}, pos + 1
    while true do
      local c = str:sub(i, i)
      if c == "" then err("unterminated string") end
      if c == '"' then pos = i + 1; return table.concat(out) end
      if c == "\\" then
        local e = str:sub(i + 1, i + 1)
        local map = { n = "\n", t = "\t", r = "\r", b = "\b", f = "\f", ["/"] = "/", ["\\"] = "\\", ['"'] = '"' }
        if e == "u" then out[#out + 1] = "?"; i = i + 6
        else out[#out + 1] = map[e] or e; i = i + 2 end
      else out[#out + 1] = c; i = i + 1 end
    end
  end
  function value()
    ws()
    local c = str:sub(pos, pos)
    if c == "{" then
      local t = {}; pos = pos + 1; ws()
      if str:sub(pos, pos) == "}" then pos = pos + 1; return t end
      while true do
        ws(); local k = str_lit(); ws()
        if str:sub(pos, pos) ~= ":" then err("expected :") end
        pos = pos + 1; t[k] = value(); ws()
        local d = str:sub(pos, pos); pos = pos + 1
        if d == "}" then return t end
        if d ~= "," then err("expected , or }") end
      end
    elseif c == "[" then
      local t = {}; pos = pos + 1; ws()
      if str:sub(pos, pos) == "]" then pos = pos + 1; return t end
      while true do
        t[#t + 1] = value(); ws()
        local d = str:sub(pos, pos); pos = pos + 1
        if d == "]" then return t end
        if d ~= "," then err("expected , or ]") end
      end
    elseif c == '"' then return str_lit()
    elseif str:sub(pos, pos + 3) == "true" then pos = pos + 4; return true
    elseif str:sub(pos, pos + 4) == "false" then pos = pos + 5; return false
    elseif str:sub(pos, pos + 3) == "null" then pos = pos + 4; return nil
    else
      local num = str:match("^-?%d+%.?%d*[eE]?[-+]?%d*", pos)
      if not num or num == "" then err("unexpected " .. c) end
      pos = pos + #num; return tonumber(num)
    end
  end
  return value()
end

------------------------------------------------------------------------------
-- The stub `rex`. Spans are tables, so tests can read the text and style back.

local NOW = 1798000000 -- 2026-12-23T08:26:40Z, fixed so "ago" is predictable

local function utf8_len(s)
  local _, n = tostring(s):gsub("[^\128-\191]", "")
  return n
end

local declared = {}
rex = {
  block_type = function(spec) declared[#declared + 1] = spec end,
  tui = {
    style = function(st)
      return setmetatable({ style = st }, { __call = function(self, text) return { text = text, style = self.style } end })
    end,
    text_view = function(t) return t end,
  },
  time = {
    now = function() return NOW end,
    parse = function(s)
      local y, mo, d, h, mi, se = s:match("^(%d+)-(%d+)-(%d+)T(%d+):(%d+):(%d+)")
      if not y then error("bad time " .. s) end
      -- Days from civil, so the stub needs no timezone handling.
      y, mo, d = tonumber(y), tonumber(mo), tonumber(d)
      if mo <= 2 then y = y - 1 end
      local era = math.floor(y / 400)
      local yoe = y - era * 400
      local doy = math.floor((153 * (mo + (mo > 2 and -3 or 9)) + 2) / 5) + d - 1
      local doe = yoe * 365 + math.floor(yoe / 4) - math.floor(yoe / 100) + doy
      local days = era * 146097 + doe - 719468
      return days * 86400 + tonumber(h) * 3600 + tonumber(mi) * 60 + tonumber(se)
    end,
    format = function(t) return "2026-12-20T12:00:00Z" end,
  },
  text = { width = utf8_len },
  json = { decode = json_decode },
}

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
  self.cache.hosts = { { id = "h4", label = "Build-01", endpoints = { "unix:///tmp/rex.sock" } } }
  eq(T.host_for(self, build).id, "h4", "label")
  self.cache.hosts = { { id = "h5", label = "other", endpoints = { "elsewhere.example.com" } } }
  eq(T.host_for(self, build), nil, "no match")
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
