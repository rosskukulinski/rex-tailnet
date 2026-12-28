-- rex-tailnet: a live view of your Tailscale tailnet, as a Rex block.
--
-- Declared from init.lua with:
--
--   rex.plugin{ name = "tailnet", module = "tailnet" }
--
-- and opened with:
--
--   rex block new io.github.rosskukulinski.tailnet.peers
--
-- It reads `tailscale status --json` on the machine whose Rex server runs the
-- block, finds the peers that are Rex servers, and opens shells on them: over
-- SSH, or as Rex blocks through Rex's host list.
--
-- Built on the Lua block API that Rex Server 1.1.0-preview.2 introduced. That
-- API is experimental and undocumented, so expect this file to need changes
-- as Rex changes.

local VERSION = "0.1.0"
local FLAVOR = "io.github.rosskukulinski.tailnet.peers"
local SHELL = "com.superlogical.terminal.shell"

local TAILSCALE_PATHS = {
  "/usr/local/bin/tailscale",
  "/opt/homebrew/bin/tailscale",
  "/Applications/Tailscale.app/Contents/MacOS/Tailscale",
  "/usr/bin/tailscale",
  "/usr/sbin/tailscale",
  "/var/packages/Tailscale/target/bin/tailscale", -- Synology DSM
  "/run/current-system/sw/bin/tailscale",         -- NixOS
}
local REX_PATHS = {
  "$HOME/.local/bin/rex",
  "/opt/homebrew/bin/rex",
  "/usr/local/bin/rex",
  "/usr/bin/rex",
}

-- Styles. rex.tui.style returns a style; calling a style on text makes a span.
local S = {}
local function styles()
  if S.ok then return S end
  S.ok = rex.tui.style{ fg = "green" }
  S.okb = rex.tui.style{ fg = "green", bold = true }
  S.warn = rex.tui.style{ fg = "yellow" }
  S.bad = rex.tui.style{ fg = "red" }
  S.dim = rex.tui.style{ fg = "bright_black" }
  S.self = rex.tui.style{ fg = "cyan", bold = true }
  S.rex = rex.tui.style{ fg = "magenta", bold = true }
  S.head = rex.tui.style{ bold = true }
  S.key = rex.tui.style{ fg = "cyan" }
  return S
end

local SPARK = { "▁", "▂", "▃", "▄", "▅", "▆", "▇", "█" }

------------------------------------------------------------------------------
-- Small helpers

local function trim(s) return (tostring(s or ""):gsub("^%s+", ""):gsub("%s+$", "")) end

local function shell_quote(s) return "'" .. tostring(s):gsub("'", "'\\''") .. "'" end

local function short_name(dns)
  dns = tostring(dns or ""):gsub("%.$", "")
  return dns:match("^([^.]+)") or dns
end

local function human_bytes(n)
  n = tonumber(n) or 0
  local units = { "B", "K", "M", "G", "T" }
  local i = 1
  while n >= 1024 and i < #units do n = n / 1024; i = i + 1 end
  if i == 1 then return string.format("%d%s", n, units[i]) end
  return string.format("%.1f%s", n, units[i])
end

local function ago(seconds)
  if not seconds or seconds < 0 then return "" end
  if seconds < 90 then return string.format("%ds", seconds) end
  if seconds < 5400 then return string.format("%dm", math.floor(seconds / 60)) end
  if seconds < 172800 then return string.format("%dh", math.floor(seconds / 3600)) end
  return string.format("%dd", math.floor(seconds / 86400))
end

local function now() return tonumber(rex.time.now()) or os.time() end

local function parse_time(s)
  if not s or s == "" or s:match("^0001") then return nil end
  local ok, v = pcall(rex.time.parse, s)
  if ok then return tonumber(v) end
  return nil
end

local function sparkline(hist, width)
  if not hist or #hist == 0 then return "" end
  local max = 0
  for _, v in ipairs(hist) do if v > max then max = v end end
  local out = {}
  local first = math.max(1, #hist - width + 1)
  for i = first, #hist do
    local v = hist[i]
    if max == 0 or v == 0 then out[#out + 1] = " "
    else out[#out + 1] = SPARK[math.max(1, math.ceil(v / max * #SPARK))] end
  end
  return table.concat(out)
end

-- Strips a Rex endpoint down to the host name or address it reaches.
local function endpoint_host(ep)
  ep = tostring(ep or ""):lower()
  ep = ep:gsub("^%a[%w+.-]*://", "")   -- scheme
  ep = ep:gsub("^[^@/]*@", "")          -- user@
  ep = ep:gsub("/.*$", "")              -- path
  -- An address with two or more colons and no brackets is IPv6 without a port.
  if ep:find("^%[") or not ep:find(":.*:") then
    ep = ep:gsub(":%d+$", "")           -- port
  end
  ep = ep:gsub("^%[(.*)%]$", "%1")      -- [ipv6]
  return (ep:gsub("%.$", ""))
end

------------------------------------------------------------------------------
-- Running commands.
--
-- A block plugin's command ends when the callback that started it returns, so
-- commands run with rex.exec, which waits. Callbacks of one block run one at a
-- time, so every command here is kept short: status reads take tens of
-- milliseconds, and the Rex probe runs its requests in parallel with a short
-- timeout. Only ping and the SSH check, which a key press asks for, take longer.

local function run(self, argv, done)
  done(rex.exec(argv))
end

-- Runs the tailscale CLI. On macOS the CLI is the Tailscale app's own binary,
-- which starts the app instead of acting as a CLI unless TERM or SHLVL is set,
-- and a Rex plugin's commands get neither.
local function ts(self, args, done)
  local argv = { "/bin/sh", "-c", 'TERM=${TERM:-dumb}; export TERM; exec "$@"', "tailscale", self.cache.ts }
  for _, a in ipairs(args) do argv[#argv + 1] = a end
  run(self, argv, done)
end

local function sh(self, script, args, done)
  local argv = { "/bin/sh", "-c", script, "rex-tailnet" }
  for _, a in ipairs(args or {}) do argv[#argv + 1] = a end
  run(self, argv, done)
end

local function flash(self, text, style)
  self.cache.flash = { text = text, style = style, at = now() }
  self:redraw()
end

------------------------------------------------------------------------------
-- Demo data, for screenshots and for trying the block without a tailnet.

local function demo_status()
  local t = now()
  local function iso(sec)
    return rex.time.format and rex.time.format(t - sec) or "2026-01-01T00:00:00Z"
  end
  local n = 0
  local function peer(name, os, user, tags, online, addr, relay, rx, tx, lastseen)
    n = n + 1
    return {
      HostName = name, DNSName = name .. ".example-tailnet.ts.net.", OS = os,
      TailscaleIPs = { "100.64.0." .. (10 + n), "fd7a:115c:a1e0::" .. (10 + n) },
      UserID = user, Tags = tags, Online = online, Active = addr ~= "" or relay ~= "",
      CurAddr = addr, Relay = relay, RxBytes = rx, TxBytes = tx,
      LastSeen = online and "0001-01-01T00:00:00Z" or iso(lastseen or 0),
    }
  end
  return {
    BackendState = "Running",
    CurrentTailnet = { Name = "example.com", MagicDNSSuffix = "example-tailnet.ts.net" },
    Self = peer("workstation", "macOS", 1, nil, true, "", "", 0, 0),
    User = { ["1"] = { LoginName = "alice@example.com" }, ["2"] = { LoginName = "bob@example.com" } },
    Peer = {
      a = peer("studio", "macOS", 1, nil, true, "192.168.1.41:41641", "", 7340032 + t % 900000, 1048576),
      b = peer("studio-rex", "macOS", 1, nil, true, "", "", 0, 0),
      c = peer("nas", "linux", 1, { "tag:server" }, true, "192.168.1.40:41641", "", 912384, 204800),
      d = peer("build-01", "linux", 1, { "tag:ci" }, true, "", "sea", 51200, 8192),
      e = peer("pihole", "linux", 1, { "tag:dns" }, true, "", "", 0, 0),
      f = peer("bob-laptop", "windows", 2, nil, false, "", "", 0, 0, 3 * 86400),
      g = peer("alice-phone", "iOS", 1, nil, true, "", "sfo", 2048, 1024),
      h = peer("old-ipad", "iOS", 2, nil, false, "", "", 0, 0, 40 * 86400),
    },
  }
end

------------------------------------------------------------------------------
-- Turning `tailscale status --json` into rows.

local function owner_of(st, p)
  if p.Tags and #p.Tags > 0 then return p.Tags[1] end
  local u = st.User and st.User[tostring(p.UserID)]
  local login = u and u.LoginName or ""
  return login:match("^([^@]+)") or login
end

local function path_of(p)
  if not p.Online then return "offline", "dim" end
  if p.CurAddr and p.CurAddr ~= "" then return "direct", "ok" end
  if p.PeerRelay and p.PeerRelay ~= "" then return "peer relay", "warn" end
  if p.Active and p.Relay and p.Relay ~= "" then return "relay " .. p.Relay, "warn" end
  return "idle", "dim"
end

-- What to say when Tailscale's backend isn't running, or nil when it is, or
-- when the status doesn't have a state.
local BACKEND_MESSAGES = {
  NeedsLogin = "Tailscale is logged out (NeedsLogin). Run `tailscale up` on this machine.",
  Stopped = "Tailscale is stopped (Stopped). Run `tailscale up` on this machine.",
  Starting = "Tailscale is starting (Starting).",
  NeedsMachineAuth = "This device needs an admin's approval to join the tailnet (NeedsMachineAuth).",
}

local function backend_message(state)
  if type(state) ~= "string" or state == "" or state == "Running" then return nil end
  return BACKEND_MESSAGES[state] or ("Tailscale isn't ready (" .. state .. ").")
end

local function build_peers(self, st)
  local self_online = backend_message(st.BackendState) == nil
  local prev = self.cache.peers_by_id or {}
  local rows, by_id = {}, {}
  local function add(id, p, is_self)
    local dns = tostring(p.DNSName or ""):gsub("%.$", "")
    local old = prev[id]
    local rx, tx = tonumber(p.RxBytes) or 0, tonumber(p.TxBytes) or 0
    local hist = old and old.hist or {}
    if old then
      local d = math.max(0, (rx - old.rx) + (tx - old.tx))
      hist[#hist + 1] = d
      while #hist > 24 do table.remove(hist, 1) end
    end
    local r = {
      id = id, self = is_self, raw = p,
      name = dns ~= "" and short_name(dns) or tostring(p.HostName or "?"),
      dns = dns, hostname = p.HostName, os = p.OS or "",
      ips = p.TailscaleIPs or {}, owner = owner_of(st, p),
      online = p.Online == true, active = p.Active == true,
      last_seen = parse_time(p.LastSeen),
      rx = rx, tx = tx, hist = hist,
      tags = p.Tags or {},
      ssh = p.sshHostKeys ~= nil and #p.sshHostKeys > 0,
      exit_node = p.ExitNode == true, exit_option = p.ExitNodeOption == true,
      cur_addr = p.CurAddr, relay = p.Relay,
    }
    if is_self then r.online, r.path, r.path_style = self_online, "this device", "self"
    else r.path, r.path_style = path_of(p) end
    rows[#rows + 1] = r
    by_id[id] = r
  end
  if st.Self then add("self", st.Self, true) end
  for id, p in pairs(st.Peer or {}) do
    -- Sharee nodes, such as Funnel's ingress relays, aren't devices of the
    -- tailnet; `tailscale status` leaves them out too.
    -- Mullvad exit nodes number in the hundreds when the add-on is on, so
    -- they only show with {"mullvad":true}.
    local mullvad = false
    for _, t in ipairs(p.Tags or {}) do if t == "tag:mullvad-exit-node" then mullvad = true end end
    if not p.ShareeNode and (self.options.mullvad or not mullvad) then add(id, p, false) end
  end
  self.cache.peers = rows
  self.cache.peers_by_id = by_id
  self.cache.tailnet = st.CurrentTailnet and st.CurrentTailnet.Name or (st.MagicDNSSuffix or "")
  self.cache.backend = st.BackendState
  self.cache.updated = now()
end

------------------------------------------------------------------------------
-- Rex awareness: which peers are Rex servers, and which are in the host list.

local function load_hosts(self)
  local res = rex.call("hosts.list", {})
  local list = {}
  if res and res.hosts then
    for k, h in pairs(res.hosts) do
      if type(h) == "table" then
        h.id = h.id or (type(k) == "string" and k or nil)
        list[#list + 1] = h
      end
    end
  end
  self.cache.hosts = list
  local st = rex.call("server.status", {})
  if st then
    self.cache.server_dns = st.tailscale and st.tailscale.dns_name and
      tostring(st.tailscale.dns_name):gsub("%.$", ""):lower() or nil
  end
end

-- The host record that reaches this peer, if any.
local function host_for(self, r)
  local names = { [r.name:lower()] = true, [r.dns:lower()] = true }
  if r.hostname then names[tostring(r.hostname):lower()] = true end
  for _, ip in ipairs(r.ips) do names[ip:lower()] = true end
  names[""] = nil -- a device with no MagicDNS name isn't every Unix socket's
  for _, h in ipairs(self.cache.hosts or {}) do
    for _, ep in ipairs(h.endpoints or {}) do
      if names[endpoint_host(ep)] then return h end
    end
  end
  -- A host whose endpoint names nothing on the tailnet, such as a Unix socket
  -- or an SSH alias, still matches by its label.
  for _, h in ipairs(self.cache.hosts or {}) do
    if tostring(h.label or ""):lower() == r.name:lower() then return h end
  end
  return nil
end

-- What the Rex column shows for a peer: "this", a host label, "rex", or "".
local function rex_of(self, r)
  if self.cache.server_dns and r.dns:lower() == self.cache.server_dns then return "this server", "self" end
  local h = host_for(self, r)
  if h then return "★ " .. tostring(h.label), "rex" end
  local probe = (self.cache.rex_probe or {})[r.dns]
  if probe == "rex" then return "rex", "rex" end
  local v = (self.cache.rex_verified or {})[r.name]
  if v and v.ok then return "rex (ssh)", "rex" end
  return "", "dim"
end

-- Every online peer with a MagicDNS name is asked for /api/control over
-- HTTPS. A Rex server answers 426 (Upgrade Required), because the path only
-- takes WebSockets. That needs no sign-in, and other servers answer 404 or
-- don't answer at all within the timeout.
--
-- Each name is pinned to the peer's Tailscale IP with --resolve, so the probe
-- works on machines whose Tailscale doesn't do MagicDNS, such as Synology's.
local PROBE = [[
curl=$1; shift
while [ $# -ge 2 ]; do
  h=$1; ip=$2; shift 2
  ( c=$("$curl" -s --connect-timeout 1 -m 1.5 --resolve "$h:443:$ip" -o /dev/null -w '%{http_code}' "https://$h/api/control" 2>/dev/null); echo "$h ${c:-000}" ) &
done
wait
]]

local function probe_rex(self)
  if self.cache.probing or self.options.probe == false or self.options.demo then return end
  local targets = { self.options.curl or "curl" }
  for _, r in ipairs(self.cache.peers or {}) do
    local ip4
    for _, ip in ipairs(r.ips) do if ip:find("^%d+%.%d+%.%d+%.%d+$") then ip4 = ip; break end end
    if r.online and not r.self and r.dns ~= "" and ip4 then
      targets[#targets + 1] = r.dns
      targets[#targets + 1] = ip4
    end
  end
  if #targets == 1 then return end
  self.cache.probing = true
  sh(self, PROBE, targets, function(res)
    self.cache.probing = false
    local found = {}
    for line in tostring(res.stdout or ""):gmatch("[^\n]+") do
      local h, code = line:match("^(%S+)%s+(%d+)")
      if h then found[h] = (code == "426") and "rex" or "no" end
    end
    self.cache.rex_probe = found
    self.cache.probed = now()
    self:redraw()
  end)
end

------------------------------------------------------------------------------
-- Finding the tools, and refreshing.

local FIND = [[
ts="$1"; shift
if [ -n "$ts" ]; then
  # An explicit path is used as given, or reported missing.
  [ -x "$ts" ] && echo "ts=$ts"
else
  for p in "$@"; do case "$p" in rex:*) continue;; esac; if [ -x "$p" ]; then echo "ts=$p"; break; fi; done
  command -v tailscale >/dev/null 2>&1 && echo "ts=$(command -v tailscale)"
fi
for p in "$@"; do case "$p" in rex:*) p=$(eval echo "${p#rex:}"); [ -x "$p" ] && { echo "rex=$p"; break; };; esac; done
command -v curl >/dev/null 2>&1 && echo "curl=yes"
]]

local function find_tools(self, done)
  if self.options.rex then self.cache.rex = self.options.rex end
  local args = { self.options.tailscale or "" }
  for _, p in ipairs(TAILSCALE_PATHS) do args[#args + 1] = p end
  for _, p in ipairs(REX_PATHS) do args[#args + 1] = "rex:" .. p end
  sh(self, FIND, args, function(res)
    for line in tostring(res.stdout or ""):gmatch("[^\n]+") do
      local k, v = line:match("^(%w+)=(.*)$")
      if k == "ts" and not self.cache.ts then self.cache.ts = v end
      if k == "rex" and not self.cache.rex then self.cache.rex = v end
    end
    done()
  end)
end

local function refresh(self)
  if self.options.demo then
    build_peers(self, demo_status())
    self.cache.rex_probe = { ["studio-rex.example-tailnet.ts.net"] = "rex" }
    self:redraw()
    return
  end
  if self.cache.refreshing then return end
  if not self.cache.ts then
    self.cache.error = self.options.tailscale
      and ("tailscale CLI not found at " .. tostring(self.options.tailscale))
      or "tailscale CLI not found. Set the block's \"tailscale\" option to its path."
    self:redraw()
    return
  end
  self.cache.refreshing = true
  ts(self, { "status", "--json" }, function(res)
    self.cache.refreshing = false
    local ok, st = pcall(rex.json.decode, res.stdout or "")
    if not res.ok or not ok or type(st) ~= "table" then
      self.cache.error = "tailscale status failed: " .. trim(res.stderr ~= "" and res.stderr or res.stdout)
    else
      build_peers(self, st)
      self.cache.error = backend_message(self.cache.backend)
      if not self.cache.probed then probe_rex(self) end
    end
    self:redraw()
  end)
end

------------------------------------------------------------------------------
-- The rows on screen, in order.

local function visible(self)
  local f = (self.state.filter or ""):lower()
  local out = {}
  for _, r in ipairs(self.cache.peers or {}) do
    local keep = true
    if not self.state.show_offline and not r.online and not r.self then keep = false end
    if self.state.rex_only and rex_of(self, r) == "" then keep = false end
    if keep and f ~= "" then
      local hay = (r.name .. " " .. r.dns .. " " .. r.os .. " " .. r.owner .. " " .. table.concat(r.ips, " ") .. " " .. table.concat(r.tags, " ")):lower()
      keep = hay:find(f, 1, true) ~= nil
    end
    if keep then out[#out + 1] = r end
  end
  table.sort(out, function(a, b)
    if a.self ~= b.self then return a.self end
    if a.online ~= b.online then return a.online end
    if a.online then return a.name < b.name end
    return (a.last_seen or 0) > (b.last_seen or 0)
  end)
  return out
end

local function selected(self)
  local rows = visible(self)
  if #rows == 0 then return nil, rows, 0 end
  local idx = 1
  for i, r in ipairs(rows) do if r.id == self.state.sel then idx = i; break end end
  return rows[idx], rows, idx
end

local function move(self, delta)
  local _, rows, idx = selected(self)
  if #rows == 0 then return end
  local i = math.max(1, math.min(#rows, idx + delta))
  self.state.sel = rows[i].id
end

------------------------------------------------------------------------------
-- Actions on the selected peer.

local function session_id(self)
  local b = rex.block(self.id)
  return b and b.session_id
end

local function split_shell(self, command, label)
  local ok, err = rex.session.new_split({
    session_id = session_id(self), anchor_id = self.id,
    direction = "horizontal", side = "after", focus = true,
    layout = rex.layout.block{ flavor = SHELL, label = label, options = { command = command } },
  })
  if not ok then flash(self, "couldn't open a split: " .. tostring(err), "bad") end
end

-- A device with no MagicDNS name goes by the HostName it reports itself, which
-- ssh would read as an option if it starts with "-". Refuses such a name.
local function ssh_safe(self, r)
  if r.name:sub(1, 1) ~= "-" then return true end
  flash(self, "can't use SSH with " .. r.name .. ": the name starts with -", "bad")
  return false
end

local function ssh_to(self, r)
  if r.self then flash(self, "that's this device", "warn"); return end
  if not ssh_safe(self, r) then return end
  split_shell(self, { "ssh", r.name }, r.name)
end

local function open_on_host(self, h)
  local sid = session_id(self)
  -- A host that was just added is still being connected to, so give it a few
  -- seconds before giving up.
  local res, err
  for _ = 1, 16 do
    res, err = rex.session.new_block({ session_id = sid, flavor = SHELL, host = h.id, label = h.label })
    if res or not tostring(err):find("not been reached", 1, true) then break end
    rex.sleep(0.5)
  end
  if not res then flash(self, "couldn't open a block on " .. tostring(h.label) .. ": " .. tostring(err), "bad"); return end
  local bid = res.block_id or (res.block_ids and res.block_ids[1])
  local ok2, err2 = rex.session.move_block({
    session_id = sid, block_id = bid, anchor_block_id = self.id, direction = "horizontal", side = "after",
  })
  if not ok2 then flash(self, "opened on " .. h.label .. ", but couldn't place it: " .. tostring(err2), "warn"); return end
  rex.session.focus_block({ session_id = sid, block_id = bid })
  flash(self, "opened a shell on Rex host " .. h.label, "ok")
end

local function put_host(self, r, endpoint)
  local label = r.name
  local res, err = rex.call("hosts.put", { host = {
    label = label, endpoints = { endpoint }, icon = "server", added_from = "rex-tailnet",
  } })
  if not res then flash(self, "couldn't add host " .. label .. ": " .. tostring(err), "bad"); return nil end
  load_hosts(self)
  return host_for(self, r)
end

-- Confirms over SSH that a peer runs Rex, without needing Tailscale on it.
local function verify_ssh(self, r, done)
  if not self.cache.rex then done(false, "rex CLI not found on this machine"); return end
  flash(self, "checking for Rex on " .. r.name .. " over SSH…", "dim")
  run(self, { self.cache.rex, "--autostart=false", "--timeout", "8s", "-S", "ssh://" .. r.name, "api", "call", "server.version" }, function(res)
    local ok, v = pcall(rex.json.decode, res.stdout or "")
    local verified = self.cache.rex_verified or {}
    if res.ok and ok and type(v) == "table" and v.rex_version then
      verified[r.name] = { ok = true, version = v.rex_version }
      self.cache.rex_verified = verified
      done(true, v.rex_version)
    else
      verified[r.name] = { ok = false }
      self.cache.rex_verified = verified
      done(false, trim(res.stderr ~= "" and res.stderr or res.stdout))
    end
  end)
end

-- Adds the peer to Rex's host list: by its tailnet name when it runs Rex's
-- built-in Tailscale, otherwise over SSH once SSH shows it has Rex.
local function add_host(self, r, then_open)
  if r.self then flash(self, "that's this device", "warn"); return end
  local existing = host_for(self, r)
  if existing then
    if then_open then open_on_host(self, existing) else flash(self, r.name .. " is already Rex host " .. existing.label, "dim") end
    return
  end
  local function added(h, how)
    if not h then return end
    if then_open then open_on_host(self, h) else flash(self, "added Rex host " .. h.label .. " (" .. how .. ")", "ok") end
  end
  if (self.cache.rex_probe or {})[r.dns] == "rex" then
    added(put_host(self, r, r.dns), "tailnet")
    return
  end
  if not ssh_safe(self, r) then return end
  verify_ssh(self, r, function(ok, info)
    if ok then added(put_host(self, r, "ssh://" .. r.name), "ssh, " .. info)
    else flash(self, "no Rex server found on " .. r.name .. ": " .. tostring(info), "bad") end
    self:redraw()
  end)
end

local function ping(self, r)
  if r.self or not self.cache.ts then return end
  local pings = self.cache.pings or {}
  pings[r.id] = { text = "pinging…" }
  self.cache.pings = pings
  self:redraw()
  local target = r.ips[1] or r.name
  ts(self, { "ping", "-c", "1", "--timeout", "3s", target }, function(res)
    local out = trim((res.stdout or "") .. "\n" .. (res.stderr or ""))
    local via, ms = out:match("via (.-) in (%S+)")
    if via then pings[r.id] = { text = ms .. " via " .. via, ok = true }
    else pings[r.id] = { text = out:match("[^\n]*$") or "no reply" } end
    self:redraw()
  end)
end

------------------------------------------------------------------------------
-- Drawing.

local function detail_lines(self, r)
  local s = styles()
  local L = {}
  local function kv(k, v, st) L[#L + 1] = { s.dim(string.format("%-10s", k)), st and st(tostring(v)) or tostring(v) } end
  kv("name", r.dns ~= "" and r.dns or r.name)
  kv("addresses", table.concat(r.ips, "  "))
  kv("os", r.os)
  kv(#r.tags > 0 and "tags" or "owner", #r.tags > 0 and table.concat(r.tags, " ") or r.owner)
  if r.self then kv("status", "this device", s.self)
  elseif r.online then kv("status", "online" .. (r.active and ", active" or ""), s.ok)
  else kv("status", "offline" .. (r.last_seen and (", last seen " .. ago(now() - r.last_seen) .. " ago") or ""), s.dim) end
  if not r.self then
    local path = r.path
    if r.cur_addr and r.cur_addr ~= "" then path = path .. " " .. r.cur_addr end
    kv("path", path)
    local p = (self.cache.pings or {})[r.id]
    if p then kv("ping", p.text, p.ok and s.ok or s.warn) end
    kv("traffic", "rx " .. human_bytes(r.rx) .. "  tx " .. human_bytes(r.tx))
  end
  local extras = {}
  if r.ssh then extras[#extras + 1] = "Tailscale SSH" end
  if r.exit_option then extras[#extras + 1] = "offers exit node" end
  if r.exit_node then extras[#extras + 1] = "current exit node" end
  if #extras > 0 then kv("features", table.concat(extras, ", ")) end
  local h = host_for(self, r)
  local rx = rex_of(self, r)
  if h then kv("rex", "host " .. tostring(h.label) .. " → " .. table.concat(h.endpoints or {}, ", "), s.rex)
  elseif rx ~= "" then kv("rex", rx .. (((self.cache.rex_verified or {})[r.name] or {}).version and (" " .. self.cache.rex_verified[r.name].version) or "") .. "  (a: add host, r: open)", s.rex)
  else kv("rex", "not detected  (r: check over SSH)", s.dim) end
  return L
end

local function draw_table(self, frame, rows, idx)
  local s = styles()
  local w = frame.width
  local wide = w >= 100
  local medium = w >= 72
  local narrow = w < 60 -- a phone
  local columns, header = {}, {}
  local function col(c, title) columns[#columns + 1] = c; header[#header + 1] = s.dim(title) end
  col(1, "")
  col({ width = "auto", min_width = 8, max_width = narrow and math.max(8, w - 35) or 28 }, "device")
  if medium then col(14, "owner") end
  col(narrow and 7 or 8, "os")
  if wide then col(15, "address") end
  col(narrow and 11 or 16, "path")
  if medium then col(8, "traffic") end
  col(narrow and 11 or 14, "rex")

  local items = {}
  for _, r in ipairs(rows) do
    local dot
    if r.self then dot = s.self("◆")
    elseif r.online and r.active then dot = s.okb("●")
    elseif r.online then dot = s.ok("●")
    else dot = s.dim("○") end
    local name = r.self and s.self(r.name) or (r.online and r.name or s.dim(r.name))
    local path = r.path
    if not r.online and not r.self and r.last_seen then path = "offline " .. ago(now() - r.last_seen) end
    local pst = s[r.path_style] or s.dim
    local rxv, rxs = rex_of(self, r)
    local row = { dot, name }
    if medium then row[#row + 1] = s.dim(r.owner) end
    row[#row + 1] = r.os
    if wide then row[#row + 1] = s.dim(r.ips[1] or "") end
    row[#row + 1] = pst(path)
    if medium then row[#row + 1] = s.ok(sparkline(r.hist, 8)) end
    row[#row + 1] = (s[rxs] or s.dim)(rxv)
    items[#items + 1] = row
  end
  local head, body = frame:cut_top(1)
  head:list{ columns = columns, items = { header } }
  if #items == 0 then
    body:print(2, 2, self.cache.peers and "no peers match" or "reading tailnet…")
    return nil
  end
  return body:list{ columns = columns, items = items, selected = idx }
end

------------------------------------------------------------------------------
-- Actions. Keys and the tappable buttons both run these.

local function prompt_filter(self)
  local v = self:input{ title = "Filter devices", value = self.state.filter or "", placeholder = "name, os, owner, tag or address" }
  if v ~= nil then self.state.filter = trim(v) end
end

local ACTIONS = {
  ssh = function(self) local r = selected(self); if r then ssh_to(self, r) end end,
  rex = function(self) local r = selected(self); if r then add_host(self, r, true) end end,
  add = function(self) local r = selected(self); if r then add_host(self, r, false) end end,
  ping = function(self) local r = selected(self); if r then ping(self, r); self.state.detail = true end end,
  info = function(self) self.state.detail = not self.state.detail end,
  copy = function(self)
    local r = selected(self)
    if r then self:copy(r.dns ~= "" and r.dns or r.name); flash(self, "copied " .. (r.dns ~= "" and r.dns or r.name), "ok") end
  end,
  filter = prompt_filter,
  clear = function(self) self.state.filter = ""; self.state.rex_only = false end,
  rex_only = function(self) self.state.rex_only = not self.state.rex_only end,
  offline = function(self) self.state.show_offline = not self.state.show_offline end,
  refresh = function(self)
    self.cache.probed = nil
    load_hosts(self); refresh(self); probe_rex(self)
    flash(self, "refreshing…", "dim")
  end,
  close = function(self) self:close() end,
}

-- The button bar, most useful first. `on` says whether a toggle is on.
local BUTTONS = {
  { action = "ssh", key = "⏎", label = "ssh" },
  { action = "rex", key = "r", label = "rex" },
  { action = "info", key = "i", label = "info", on = function(self) return self.state.detail end },
  { action = "ping", key = "p", label = "ping" },
  { action = "filter", key = "/", label = "filter", on = function(self) return (self.state.filter or "") ~= "" end },
  { action = "rex_only", key = "R", label = "rex only", on = function(self) return self.state.rex_only end },
  { action = "offline", key = "o", label = "offline", on = function(self) return self.state.show_offline end },
  { action = "add", key = "a", label = "add host" },
  { action = "copy", key = "y", label = "copy" },
}

-- Lays the buttons out in rows that fit `width`. Narrow screens, such as a
-- phone's, drop the key hints and get two rows of plain labels.
local function layout_buttons(self, width)
  local with_keys = width >= 90
  local rows, row, x = {}, {}, 1
  for _, b in ipairs(BUTTONS) do
    local text = " " .. (with_keys and (b.key .. " ") or "") .. b.label .. " "
    local w = rex.text.width(text)
    if x + w - 1 > width and #row > 0 then
      rows[#rows + 1] = row; row, x = {}, 1
    end
    row[#row + 1] = { b = b, text = text, x1 = x, x2 = x + w - 1, keyw = with_keys and rex.text.width(b.key) or 0 }
    x = x + w + 1
  end
  if #row > 0 then rows[#rows + 1] = row end
  return rows
end

local function draw_buttons(self, frame, rows)
  local btn = rex.tui.style{ bg = "bright_black", fg = "white" }
  local btn_on = rex.tui.style{ bg = "cyan", fg = "black" }
  local hits = {}
  for i, row in ipairs(rows) do
    for _, c in ipairs(row) do
      local on = c.b.on and c.b.on(self)
      frame:print(c.x1, i, (on and btn_on or btn)(c.text))
      hits[#hits + 1] = { row = i, x1 = c.x1, x2 = c.x2, action = c.b.action }
    end
  end
  return hits
end

local function draw(self, frame)
  local s = styles()
  local sel, rows, idx = selected(self)

  -- Header: what's shown, or a short message after an action.
  local top, rest = frame:cut_top(1)
  local fl = self.cache.flash
  if fl and now() - fl.at < 6 then
    top:list{ columns = { "auto" }, items = { { (s[fl.style] or s.dim)(fl.text) } } }
  else
    local title
    if self.cache.updated then
      local online, total = 0, 0
      for _, r in ipairs(self.cache.peers or {}) do total = total + 1; if r.online then online = online + 1 end end
      title = { s.head("tailnet " .. tostring(self.cache.tailnet or "")), s.dim("  ·  "), online .. "/" .. total .. " online" }
    else
      -- Nothing to count until a status read has worked.
      title = { s.head(self.cache.error and "tailnet" or "reading tailnet…") }
    end
    if self.state.filter and self.state.filter ~= "" then title[#title + 1] = s.dim("  ·  filter "); title[#title + 1] = s.warn(self.state.filter) end
    if self.state.rex_only then title[#title + 1] = s.rex("  ·  rex only") end
    if not self.state.show_offline then title[#title + 1] = s.dim("  ·  hiding offline") end
    if self.cache.updated then title[#title + 1] = s.dim("  ·  " .. ago(now() - self.cache.updated) .. " ago") end
    top:list{ columns = { "auto" }, items = { { title } } }
  end

  -- Buttons along the bottom, which a tap or click runs.
  local brows = layout_buttons(self, frame.width)
  local body, bar = rest:cut_bottom(#brows)
  local hits = draw_buttons(self, bar, brows)
  local bar_top = frame.height - #brows
  for _, h in ipairs(hits) do h.y = bar_top + h.row end
  self.cache.hits = hits

  if self.cache.error then
    local e, b2 = body:cut_top(2)
    e:text_view(rex.tui.text_view{ wrap = true, text = self.cache.error })
    body = b2
  end

  local tablepart = body
  if self.state.detail and sel then
    local lines = detail_lines(self, sel)
    local detail
    if body.width >= 130 then
      tablepart, detail = body:cut_right(56)
    else
      local n = math.min(#lines + 1, math.max(4, body.height - 6))
      tablepart, detail = body:cut_bottom(n)
    end
    local _, dbody = detail:cut_top(1)
    dbody:list{ columns = { 10, "auto" }, items = lines }
  end
  self.cache.list = draw_table(self, tablepart, rows, idx)
  self.cache.list_rows = rows
end

-- Taps and clicks: the header filters, a button runs its action, a row is
-- selected, and a tap on the row that is already selected shows its details.
local function on_mouse(self, ev)
  local b = tostring(ev.button or "")
  if b:find("up", 1, true) then move(self, -3); return end
  if b:find("down", 1, true) then move(self, 3); return end
  if ev.kind ~= "press" or (b ~= "left" and b ~= "") then return end
  local x, y = ev.x or 0, ev.y or 0
  if y == 1 then prompt_filter(self); return end
  for _, h in ipairs(self.cache.hits or {}) do
    if y == h.y and x >= h.x1 and x <= h.x2 then ACTIONS[h.action](self); return end
  end
  local l, rows = self.cache.list, self.cache.list_rows
  if not l or not rows then return end
  local i = l:at(x, y)
  local r = i and rows[i]
  if not r then return end
  if self.state.sel == r.id then self.state.detail = not self.state.detail
  else self.state.sel = r.id end
end

------------------------------------------------------------------------------
-- The block type.

local function act(name) return function(self) ACTIONS[name](self) end end

rex.block_type{
  name = FLAVOR,
  title = "Tailnet",
  description = "Your Tailscale tailnet: devices, how they connect, and which run Rex. Opens SSH and Rex shells on them.",

  create = function(self, opts)
    if self.state.show_offline == nil then self.state.show_offline = true end
    self.state.detail = self.state.detail or false
    load_hosts(self)
    local interval = tonumber(self.options.refresh) or 5
    local function start()
      refresh(self)
      self:every(interval, function() refresh(self) end)
      self:every(tonumber(self.options.probe_every) or 60, function() probe_rex(self); load_hosts(self) end)
      self:every(1, function() self:redraw() end) -- keeps "updated Ns ago" and messages current
    end
    if self.options.demo then start() else find_tools(self, start) end
  end,

  draw = draw,

  on = { mouse = on_mouse },

  keys = {
    j = function(self) move(self, 1) end,
    down = function(self) move(self, 1) end,
    k = function(self) move(self, -1) end,
    up = function(self) move(self, -1) end,
    g = function(self) move(self, -100000) end,
    home = function(self) move(self, -100000) end,
    G = function(self) move(self, 100000) end,
    ["end"] = function(self) move(self, 100000) end,
    pagedown = function(self) move(self, 10) end,
    pageup = function(self) move(self, -10) end,

    enter = act("ssh"),
    r = act("rex"),
    a = act("add"),
    p = act("ping"),
    i = act("info"),
    y = act("copy"),
    ["/"] = act("filter"),
    escape = act("clear"),
    R = act("rex_only"),
    o = act("offline"),
    u = act("refresh"),
    q = act("close"),
  },
}

-- The internals are returned for the unit tests in tests/unit; Rex ignores
-- what a plugin module returns.
return {
  version = VERSION,
  flavor = FLAVOR,
  _internal = {
    short_name = short_name, human_bytes = human_bytes, ago = ago, sparkline = sparkline,
    endpoint_host = endpoint_host, owner_of = owner_of, path_of = path_of,
    backend_message = backend_message, build_peers = build_peers, host_for = host_for, rex_of = rex_of,
    visible = visible, selected = selected, move = move,
    layout_buttons = layout_buttons, demo_status = demo_status,
    ACTIONS = ACTIONS, BUTTONS = BUTTONS,
  },
}
