-- Property tests for the parts of tailnet.lua that read untrusted input: the
-- status document (devices name themselves) and Rex host endpoints. They run
-- in a stock Lua 5.1 or LuaJIT, outside Rex:
--
--   lua5.1 tests/unit/properties.lua [SEED]
--
-- Run from the repository root. The seed defaults to a fixed one, and the same
-- seed generates the same inputs in every Lua. A failure prints the seed and
-- the input that caused it.

local ROOT = (arg and arg[0] or "tests/unit/properties.lua"):gsub("tests/unit/properties%.lua$", "")
if ROOT == "" then ROOT = "./" end

local DOCS, ENDPOINTS = 10000, 100000
local SEED = tonumber(arg and arg[1] or 20261226)
if not SEED or SEED % 1 ~= 0 then io.stderr:write("the seed must be a whole number\n"); os.exit(2) end

local stub = dofile(ROOT .. "tests/unit/stub.lua")
local T = dofile(ROOT .. "tailnet.lua")._internal

------------------------------------------------------------------------------
-- Random values. math.random differs between Lua builds, so this has its own
-- generator (Park-Miller), whose products fit in a double.

local state
local function reseed() state = SEED % 2147483646 + 1 end
local function int(lo, hi)
  state = state * 16807 % 2147483647
  return lo + math.floor(state / 2147483647 * (hi - lo + 1))
end
local function chance(percent) return int(1, 100) <= percent end
local function pick(t) return t[int(1, #t)] end
local function maybe(v) if chance(80) then return v end end -- a field that can be missing

local function list(max, gen)
  local out = {}
  for i = 1, int(0, max) do out[i] = gen() end
  return out
end

local function chars(set, lo, hi)
  local out = {}
  for i = 1, int(lo, hi) do local n = int(1, #set); out[i] = set:sub(n, n) end
  return table.concat(out)
end

local function label() return chars("abcxyz", 1, 1) .. chars("abcxyz0123456789-", 0, 8) .. chars("abc019", 1, 1) end

local function ipv4() return int(0, 255) .. "." .. int(0, 255) .. "." .. int(0, 255) .. "." .. int(0, 255) end

-- Full or shortened with "::" anywhere, including at either end.
local function ipv6()
  local function groups(n)
    local out = {}
    for i = 1, n do out[i] = chars(chance(50) and "0123456789" or "0123456789abcdef", 1, 4) end
    return table.concat(out, ":")
  end
  if chance(20) then return groups(8) end
  local before = int(0, 6)
  return groups(before) .. "::" .. groups(int(0, 6 - before))
end

local ODD_NAMES = {
  "", ".", "..", "-", "--", "-oProxyCommand=x", "-F/tmp/x", "?", "%d+", "[x", "a b", "x@y", "a/b", "a:22",
  "Ross’s Mac", "日本", "line\nbreak", "'; true '",
}
local function name() return chance(30) and pick(ODD_NAMES) or label() end

local function peer()
  local dns
  if chance(70) then dns = name() .. pick({ "", ".", ".fixture.ts.net", ".fixture.ts.net." }) end
  return {
    HostName = maybe(name()), DNSName = dns,
    OS = maybe(pick({ "", "linux", "macOS", "iOS", "windows" })),
    TailscaleIPs = maybe(list(3, function() return chance(50) and ipv4() or ipv6() end)),
    UserID = maybe(int(0, 4)),
    Tags = maybe(list(2, function() return pick({ "tag:ci", "tag:server", "tag:mullvad-exit-node", "" }) end)),
    Online = maybe(chance(60)), Active = maybe(chance(50)),
    CurAddr = maybe(pick({ "", "192.0.2.1:41641", "[2001:db8::1]:41641" })),
    PeerRelay = maybe(pick({ "", "192.0.2.2:7777" })), Relay = maybe(pick({ "", "sea", "fra" })),
    RxBytes = maybe(int(0, 1e9)), TxBytes = maybe(int(0, 1e9)),
    LastSeen = maybe(pick({
      "", "0001-01-01T00:00:00Z", "2026-12-20T12:00:00Z", "2026-11-01T12:00:00.123456789Z",
      "2026-12-20T12:00:00-08:00", "not a time",
    })),
    sshHostKeys = maybe(list(1, function() return "ssh-ed25519 AAAAfixture" end)),
    ExitNode = maybe(chance(10)), ExitNodeOption = maybe(chance(10)), ShareeNode = maybe(chance(10)),
  }
end

local BACKEND_STATES = { "", "NeedsLogin", "Stopped", "Starting", "NeedsMachineAuth", "InUseOtherUser" }

local function status()
  local users, peers = {}, {}
  for i = 0, 3 do users[tostring(i)] = maybe({ LoginName = maybe(pick({ "", "alice@example.com", "bob", "@" })) }) end
  -- IDs come from a small range, so that a second document shares some devices.
  for _ = 1, int(0, 10) do peers["nodekey:" .. int(1, 12)] = peer() end
  return {
    BackendState = maybe(chance(70) and "Running" or pick(BACKEND_STATES)), MagicDNSSuffix = maybe("fixture.ts.net"),
    CurrentTailnet = maybe({ Name = maybe("example.com") }),
    Self = maybe(peer()), User = maybe(users), Peer = maybe(peers),
  }
end

-- An endpoint, and the host that it names.
local function endpoint()
  local kind = int(1, 4)
  local host, want
  if kind == 1 then host = label(); for _ = 1, int(0, 3) do host = host .. "." .. label() end
  elseif kind == 2 then host = ipv4()
  else host = ipv6() end
  want = host
  if kind == 3 then host = "[" .. host .. "]" end
  if kind == 1 and chance(20) then host = host .. "." end
  if chance(20) then host = host:upper() end
  -- A bare IPv6 address can't have a port: ":22" would read as its last group.
  local port = kind ~= 4 and chance(50) and ":" .. int(1, 65535) or ""
  return pick({ "", "ssh://", "https://", "tailnet://", "SSH://", "x-y+z.1://" })
    .. pick({ "", "alice@", "a.b-c@", "alice:pw@" }) .. host .. port
    .. pick({ "", "/", "/api/control", "/a@b:22", "/x://y:1/" }), want
end

------------------------------------------------------------------------------
-- Checks.

local function check(cond, what, ...) if not cond then error(what:format(...), 0) end end

local function dump(v)
  if type(v) == "string" then return ("%q"):format(v) end
  if type(v) ~= "table" then return tostring(v) end
  local keys, out = {}, {}
  for k in pairs(v) do keys[#keys + 1] = k end
  table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
  for i, k in ipairs(keys) do out[i] = "[" .. dump(k) .. "] = " .. dump(v[k]) end
  return "{ " .. table.concat(out, ", ") .. " }"
end

-- visible(): self, then online, then offline, each a device of the document,
-- and only once.
local function check_visible(self, st)
  local rows, seen, rank = T.visible(self), {}, 1
  for _, r in ipairs(rows) do
    check(not seen[r.id], "visible repeats %s", r.id)
    seen[r.id] = true
    local raw = st.Peer and st.Peer[r.id]
    if r.self then raw = st.Self end
    check(raw and r.raw == raw, "visible invents %s", r.id)
    local k = r.self and 1 or r.online and 2 or 3
    check(k >= rank, "visible puts %s after a row that belongs below it", r.id)
    rank = k
  end
  return rows
end

-- What `ssh` gets, from both actions that use it.
local function check_ssh(self, r)
  self.state.sel = r.id
  for _, action in ipairs({ "ssh", "rex" }) do
    for i = #stub.calls, 1, -1 do stub.calls[i] = nil end
    T.ACTIONS[action](self)
    local ran
    for _, c in ipairs(stub.calls) do
      if c.fn == "new_split" then
        ran = true
        local argv = c.arg.layout.options.command
        check(#argv == 2 and argv[1] == "ssh" and argv[2] == r.name, "ssh gets %s for %q", dump(argv), r.name)
        check(argv[2]:sub(1, 1) ~= "-", "ssh gets %q as an option", argv[2])
      elseif c.fn == "exec" then
        for _, a in ipairs(c.arg) do check(a:sub(1, 7) ~= "ssh://-", "rex gets %q", a) end
      end
    end
    if action == "ssh" then
      check((ran or false) == (not r.self and r.name:sub(1, 1) ~= "-"), "ssh to %q: ran is %s", r.name, tostring(ran))
    end
  end
end

local function check_status(input)
  local self = {
    id = "b1", state = { show_offline = true }, options = { mullvad = input.mullvad },
    cache = { rex = "/bin/rex", rex_probe = input.probe, hosts = {} }, redraw = function() end,
  }
  -- The second document shares devices with the first, so it uses their history.
  for _, st in ipairs({ input.first, input.second }) do
    T.build_peers(self, st)
    local rows = check_visible(self, st)
    local backend = st.BackendState or ""
    local running = backend == "" or backend == "Running"
    check(#rows == #self.cache.peers, "visible shows %d of %d devices", #rows, #self.cache.peers)
    for _, r in ipairs(rows) do
      if r.self then check(r.online == running, "this device's online is %s in state %q", tostring(r.online), backend) end
      check(#r.hist <= 24, "%d traffic samples", #r.hist)
      for _, v in ipairs(r.hist) do check(v >= 0, "negative traffic %s", tostring(v)) end
      -- Any address of a device, as an endpoint, finds it.
      for _, ip in ipairs(r.ips) do
        self.cache.hosts = { { id = "h1", label = "\0", endpoints = { ip } } }
        check(T.host_for(self, r), "host_for doesn't match %q by %s", r.name, ip)
      end
      -- A Unix socket names no device.
      self.cache.hosts = { { id = "h1", label = "\0", endpoints = { "unix:///tmp/rex.sock" } } }
      check(not T.host_for(self, r), "host_for matches %q to a Unix socket", r.name)
      self.cache.hosts = {}
      check_ssh(self, r)
    end
  end
  self.cache.hosts = input.hosts
  T.move(self, input.move)
  check(#self.cache.peers == 0 or T.selected(self).id == self.state.sel, "move selects a row that isn't shown")
  for k, v in pairs(input.state) do self.state[k] = v end
  check_visible(self, input.second)
end

local function status_input()
  local first, second = status(), status()
  -- Rex runs on some of the devices, and some of them are already hosts.
  local probe, hosts = {}, {}
  for i = 1, 12 do
    local p = (second.Peer or {})["nodekey:" .. i]
    if p and p.DNSName and chance(30) then probe[(p.DNSName:gsub("%.$", ""))] = "rex" end
    if p and chance(30) then hosts[#hosts + 1] = { id = "h" .. i, label = maybe(name()), endpoints = maybe(p.TailscaleIPs) } end
  end
  return {
    first = first, second = second, probe = probe, hosts = hosts, mullvad = chance(50), move = int(-12, 12),
    state = { show_offline = chance(50), rex_only = chance(30), filter = pick({ "", "a", "linux", "tag:", "%", "[" }) },
  }
end

------------------------------------------------------------------------------

local failures = 0
local function property(what, count, gen, fn)
  reseed()
  local t0 = os.clock()
  for i = 1, count do
    local input, want = gen()
    local passed, err = pcall(fn, input, want)
    if not passed then
      failures = failures + 1
      io.write(("FAIL   %s\n       %s\n       seed %d, case %d, input:\n       %s\n"):format(
        what, tostring(err), SEED, i, dump(input)))
      return
    end
  end
  io.write(("ok     %s (%d cases, %.1f s)\n"):format(what, count, os.clock() - t0))
end

io.write(("seed %d\n"):format(SEED))

property("endpoint_host returns the host of any endpoint", ENDPOINTS, endpoint, function(ep, want)
  local got = T.endpoint_host(ep)
  check(got == want, "got %q, want %q", got, want)
end)

property("any status documents build, sort, match hosts and run ssh safely", DOCS, status_input, check_status)

os.exit(failures == 0 and 0 or 1)
