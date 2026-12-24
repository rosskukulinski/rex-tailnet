#!/bin/sh
# Tests install.sh against throwaway config directories. Needs no Rex: PATH
# is cut down so the script finds no rex to reload.
#
#   sh tests/test_install.sh
set -eu

root=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }
run() { env -i HOME="$tmp/home" PATH=/usr/bin:/bin "$@" sh "$root/install.sh" >"$tmp/out" 2>&1 || { cat "$tmp/out"; fail "install.sh exited $?"; }; }

mkdir -p "$tmp/home"

# A fresh install creates init.lua with the plugin and the action.
run XDG_CONFIG_HOME="$tmp/xdg"
cfg="$tmp/xdg/rex"
cmp -s "$root/tailnet.lua" "$cfg/tailnet.lua" || fail "tailnet.lua not copied"
grep -q 'rex.plugin{ name = "tailnet", module = "tailnet" }' "$cfg/init.lua" || fail "plugin line missing"
grep -q 'name = "tailnet_open"' "$cfg/init.lua" || fail "action missing"
grep -q "no Rex server is running\|open it with" "$tmp/out" || fail "unexpected output: $(cat "$tmp/out")"
echo "ok     fresh install"

# Running it again changes nothing in init.lua.
cp "$cfg/init.lua" "$tmp/init.before"
run XDG_CONFIG_HOME="$tmp/xdg"
cmp -s "$tmp/init.before" "$cfg/init.lua" || fail "second run changed init.lua"
grep -q "already loads the plugin" "$tmp/out" || fail "second run didn't notice the plugin"
echo "ok     second run leaves init.lua alone"

# An existing init.lua keeps its own lines, and gets ours after them.
mkdir -p "$tmp/xdg2/rex"
printf 'rex.bind("ctrl+b>c", "pane.new")\n' >"$tmp/xdg2/rex/init.lua"
run XDG_CONFIG_HOME="$tmp/xdg2"
head -1 "$tmp/xdg2/rex/init.lua" | grep -q 'rex.bind("ctrl+b>c"' || fail "existing line lost"
grep -q 'module = "tailnet"' "$tmp/xdg2/rex/init.lua" || fail "plugin not appended"
echo "ok     existing init.lua is kept"

# REX_CONFIG picks the file, and tailnet.lua goes next to it.
run REX_CONFIG="$tmp/custom/my-init.lua"
[ -f "$tmp/custom/tailnet.lua" ] || fail "tailnet.lua not next to REX_CONFIG"
grep -q 'module = "tailnet"' "$tmp/custom/my-init.lua" || fail "REX_CONFIG not written"
echo "ok     REX_CONFIG"

# Without XDG_CONFIG_HOME it uses ~/.config/rex.
run
[ -f "$tmp/home/.config/rex/tailnet.lua" ] || fail "HOME/.config/rex not used"
echo "ok     defaults to ~/.config/rex"

# An update replaces an old tailnet.lua.
echo "-- old" >"$cfg/tailnet.lua"
run XDG_CONFIG_HOME="$tmp/xdg"
cmp -s "$root/tailnet.lua" "$cfg/tailnet.lua" || fail "tailnet.lua not updated"
echo "ok     updates tailnet.lua"

echo "install.sh: all tests passed"
