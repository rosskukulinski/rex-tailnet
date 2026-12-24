#!/bin/sh
# Installs rex-tailnet into your Rex config directory.
#
#   ./install.sh              from a checkout
#   curl -fsSL https://raw.githubusercontent.com/rosskukulinski/rex-tailnet/main/install.sh | sh
#
# It copies tailnet.lua next to init.lua, adds the plugin and the "Open
# Tailnet" action to init.lua if they aren't there yet, and asks a running
# Rex server to reload its config. Running it again updates tailnet.lua and
# leaves init.lua alone.
set -eu

REPO_RAW="${REX_TAILNET_RAW:-https://raw.githubusercontent.com/rosskukulinski/rex-tailnet/main}"

if [ -n "${REX_CONFIG:-}" ]; then
	CONFIG_FILE="$REX_CONFIG"
else
	CONFIG_FILE="${XDG_CONFIG_HOME:-$HOME/.config}/rex/init.lua"
fi
CONFIG_DIR=$(dirname "$CONFIG_FILE")
mkdir -p "$CONFIG_DIR"

here=$(cd "$(dirname "$0")" 2>/dev/null && pwd || true)
fetch() {
	if [ -n "$here" ] && [ -f "$here/$1" ]; then
		cat "$here/$1"
	elif command -v curl >/dev/null 2>&1; then
		curl -fsSL "$REPO_RAW/$1"
	else
		wget -qO- "$REPO_RAW/$1"
	fi
}

fetch tailnet.lua >"$CONFIG_DIR/tailnet.lua.tmp"
mv "$CONFIG_DIR/tailnet.lua.tmp" "$CONFIG_DIR/tailnet.lua"
echo "installed $CONFIG_DIR/tailnet.lua"

if [ -f "$CONFIG_FILE" ] && grep -q 'module *= *"tailnet"' "$CONFIG_FILE"; then
	echo "$CONFIG_FILE already loads the plugin"
else
	blank=""
	[ -s "$CONFIG_FILE" ] && blank=yes
	{
		[ -n "$blank" ] && echo
		echo "-- rex-tailnet (https://github.com/rosskukulinski/rex-tailnet)"
		fetch examples/init.lua | sed -n '/^rex.plugin/,$p'
	} >>"$CONFIG_FILE"
	echo "added the plugin and the Open Tailnet action to $CONFIG_FILE"
fi

REX=$(command -v rex 2>/dev/null || true)
[ -z "$REX" ] && [ -x "$HOME/.local/bin/rex" ] && REX="$HOME/.local/bin/rex"
if [ -n "$REX" ]; then
	if "$REX" --autostart=false config reload >/dev/null 2>&1; then
		echo "reloaded the running Rex server"
	else
		echo "no Rex server is running here; it loads the plugin when it starts"
	fi
	"$REX" config check 2>&1 | grep -E '^(error|warning)' || true
fi
echo "open it with: rex block new io.github.rosskukulinski.tailnet.peers"
