-- luacov settings for tests/unit/coverage.sh. Paths are relative to the
-- repository root.
return {
  include = { "^tailnet$" },
  statsfile = "coverage/luacov.stats.out",
  reportfile = "coverage/tailnet.lua.txt",
}
