-- Turns the stats that luacov collected into its line-by-line report, and
-- prints a Markdown summary: the total, and the functions with missed lines.
-- Run by tests/unit/coverage.sh.

local luacov = require("luacov.reporter")

local Reporter = setmetatable({}, luacov.DefaultReporter)
Reporter.__index = Reporter

-- The top-level function or table each line belongs to, in file order.
local groups, group = {}, nil

local function count(line, field)
  local name = line:match("^local function ([%w_]+)") or line:match("^local ([%w_]+) =") or line:match("^(rex%.[%w_]+)")
  if name or not group then
    group = { name = name or "(top of file)", hit = 0, missed = 0, order = #groups + 1 }
    groups[#groups + 1] = group
  end
  if field then group[field] = group[field] + 1 end
end

function Reporter:on_empty_line(file, n, line)
  count(line)
  luacov.DefaultReporter.on_empty_line(self, file, n, line)
end

function Reporter:on_hit_line(file, n, line, hits)
  count(line, "hit")
  luacov.DefaultReporter.on_hit_line(self, file, n, line, hits)
end

function Reporter:on_mis_line(file, n, line)
  count(line, "missed")
  luacov.DefaultReporter.on_mis_line(self, file, n, line)
end

luacov.report(Reporter)

local hit, missed, partial = 0, 0, {}
for _, g in ipairs(groups) do
  hit, missed = hit + g.hit, missed + g.missed
  if g.missed > 0 then partial[#partial + 1] = g end
end
assert(hit > 0, "luacov counted no lines of tailnet.lua")
table.sort(partial, function(a, b)
  if a.missed ~= b.missed then return a.missed > b.missed end
  return a.order < b.order
end)

print("### Unit test coverage of `tailnet.lua`\n")
print(("**%.2f%%** of lines (%d hit, %d missed), **unit tests only**.\n"):format(100 * hit / (hit + missed), hit, missed))
print("Code that only the integration tests run counts as missed here: Rex's Lua has no")
print("`debug.sethook`, so coverage inside a real Rex can't be measured.\n")
if #partial > 0 then
  print("| Function or table | Missed lines | Of |")
  print("| --- | ---: | ---: |")
  for _, g in ipairs(partial) do print(("| `%s` | %d | %d |"):format(g.name, g.missed, g.hit + g.missed)) end
end
