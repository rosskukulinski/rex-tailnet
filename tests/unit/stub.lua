-- The stub `rex` global that the unit and property tests share, so that
-- tailnet.lua loads in a stock Lua 5.1 or LuaJIT, outside Rex.
--
-- Sets the global `rex`, and returns the helpers that the tests use.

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

local declared = {} -- block types that the plugin registered
local calls = {}    -- what it asked Rex to run: { fn = name, arg = argument }

-- A Rex function that records its argument, then returns the given values.
local function record(fn, ...)
  local res, n = { ... }, select("#", ...)
  return function(arg)
    calls[#calls + 1] = { fn = fn, arg = arg }
    return unpack(res, 1, n)
  end
end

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
  -- Commands and API calls fail, except for opening a split.
  exec = record("exec", { ok = false, stdout = "", stderr = "stub" }),
  call = function() return nil, "stub" end,
  sleep = function() end,
  block = function(id) return { id = id, session_id = "s1" } end,
  layout = { block = function(t) return t end },
  session = {
    new_split = record("new_split", {}),
    new_block = record("new_block", nil, "stub"),
  },
}

return { json_decode = json_decode, utf8_len = utf8_len, declared = declared, calls = calls }
