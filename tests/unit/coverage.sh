#!/bin/sh
# Measures which lines of tailnet.lua the unit tests run, with luacov.
#
#   sh tests/unit/coverage.sh
#
# Needs luajit and git. The first run downloads luacov. Everything goes in
# coverage/, which git ignores: tailnet.lua.txt is the line-by-line report and
# summary.md the totals. Fails if a unit test fails, but not on low coverage.
set -eu
cd "$(dirname "$0")/../.."

# luacov 0.17.0. Fetching by commit makes git check the contents.
commit=b1f9eae400da976b93edb7f94cf5d05f538a0655
src=coverage/luacov-$commit
if [ ! -d "$src" ]; then
	rm -rf coverage/luacov.tmp
	git init -q coverage/luacov.tmp
	git -C coverage/luacov.tmp fetch -q --depth 1 https://github.com/lunarmodules/luacov "$commit"
	git -C coverage/luacov.tmp -c advice.detachedHead=false checkout -q "$commit"
	mv coverage/luacov.tmp "$src"
fi

export LUA_PATH="$src/src/?.lua"
export LUACOV_CONFIG=tests/unit/luacov.conf.lua

# luacov adds to an existing stats file, so start without one. Compiled code
# skips the debug hook luacov counts lines with, hence -joff.
rm -f coverage/luacov.stats.out coverage/tailnet.lua.txt coverage/summary.md
luajit -joff -lluacov tests/unit/run.lua
luajit tests/unit/coverage.lua > coverage/summary.md
echo
cat coverage/summary.md
