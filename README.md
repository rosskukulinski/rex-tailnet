# rex-tailnet

A live view of your [Tailscale](https://tailscale.com) tailnet, as a block in
the [Rex](https://www.superlogical.com/rex) terminal. It shows every device,
how you reach it, and which ones run Rex, and opens shells on them in a split
beside it: over SSH, or as Rex blocks through Rex's host list.

```
tailnet example.com  ·  7/9 online  ·  4s ago
  device     owner          os       address         path             traffic  rex
◆ workstation alice          macOS    100.64.0.11     this device
● alice-phone alice          iOS      100.64.0.18     relay sfo
● build-01    tag:ci         linux    100.64.0.15     relay sea
● nas         tag:server     linux    100.64.0.14     direct
● pihole      tag:dns        linux    100.64.0.16     idle
● studio      alice          macOS    100.64.0.12     direct
● studio-rex  alice          macOS    100.64.0.13     idle                      rex
○ bob-laptop  bob            windows  100.64.0.17     offline 3d
○ old-ipad    bob            iOS      100.64.0.19     offline 40d

name       build-01.example-tailnet.ts.net
addresses  100.64.0.15  fd7a:115c:a1e0::15
os         linux
tags       tag:ci
status     online, active
path       relay sea
traffic    rx 50.0K  tx 8.0K
rex        not detected  (r: check over SSH)
 ⏎ ssh   r rex   i info   p ping   / filter   R rex only   o offline   a add host   y copy
```

(That's the built-in demo data. Open the block with `{"demo":true}` to see it
without a tailnet.)

It's one Lua file, written against the custom block API that Rex Server
**1.1.0-preview.2** introduced. That API is experimental and not documented
yet, so this plugin may break as Rex changes. It has been tried on 1.1.0-preview.2
and 1.1.0-preview.3, on macOS and on Linux (Synology DSM).

## What it does

- **Lists the tailnet.** Every device in `tailscale status --json`, refreshed
  every 5 seconds: online or offline (and when it was last seen), owner or
  first tag, OS, address, and the path to it: direct, through a DERP relay
  (`relay sea`), through a peer relay, or idle. A sparkline shows traffic to
  each device since the block opened.
- **Finds Rex servers.** Every minute it asks each online device for
  `https://<name>/api/control`. A Rex server with built-in Tailscale answers
  `426 Upgrade Required`, because that path only takes WebSockets, so this
  needs no sign-in. Devices that are already in Rex's host list are marked
  `★ label`. Rex servers that you reach over SSH (no built-in Tailscale) are
  found when you press `r` on them.
- **Opens shells.**
  - `enter` opens `ssh <device>` in a split.
  - `r` opens a Rex shell on the device, in a split in this session. If the
    device isn't in the host list yet, it adds it first: by its tailnet name
    when it runs Rex's built-in Tailscale, or as `ssh://<device>` after
    checking over SSH that it runs Rex.
  - `a` adds the device to the host list without opening anything. After
    that, `rex -S <device>`, `rex split -H <device>` and Rex for Mac's host
    menu all know it.

### Touch and mouse

Everything works by tapping, for Rex for iOS:

- Tap a device to select it. Tap it again to show or hide its details.
- The buttons along the bottom run the actions in the table below. On a narrow
  screen they wrap onto two rows and drop the key hints. A toggle that is on,
  such as **rex only**, is highlighted.
- Tap the header to filter.
- Scroll or swipe to move through the list.

### Keys

| Key | Does |
| --- | --- |
| `j` `k` `↑` `↓` `g` `G` `PgUp` `PgDn` | Move |
| `enter` | SSH to the device in a split |
| `r` | Open a Rex shell on the device, adding it as a host if needed |
| `a` | Add the device to Rex's host list |
| `p` | Ping it with `tailscale ping` and show the result in the details |
| `i` | Show or hide details |
| `/` | Filter by name, OS, owner, tag or address |
| `esc` | Clear the filter |
| `R` | Show only Rex servers |
| `o` | Show or hide offline devices |
| `y` | Copy the device's MagicDNS name |
| `u` | Refresh now, and look for Rex servers again |
| `q` | Close the block |

## Install

You need Rex Server 1.1.0-preview.2 or later (the **Preview** channel), and
the `tailscale` CLI on the machine whose Rex server runs the block.

```sh
curl -fsSL https://raw.githubusercontent.com/rosskukulinski/rex-tailnet/main/install.sh | sh
```

or from a checkout:

```sh
git clone https://github.com/rosskukulinski/rex-tailnet
cd rex-tailnet && ./install.sh
```

The script copies `tailnet.lua` to `~/.config/rex/` (or next to `$REX_CONFIG`),
appends the lines in [`examples/init.lua`](examples/init.lua) to `init.lua`
unless it already loads the plugin, and runs `rex config reload`. To do it by
hand, copy `tailnet.lua` next to your `init.lua` and add:

```lua
rex.plugin{ name = "tailnet", module = "tailnet" }
```

## Open it

- In Rex for Mac or iOS: **Open Tailnet** in the command palette (from the action
  that `examples/init.lua` adds). Bind it to a key with
  `rex.bind("ctrl+b>t", "tailnet_open")`.
- From a terminal in Rex: `rex block new io.github.rosskukulinski.tailnet.peers`
- On another host: `rex block new -H nas io.github.rosskukulinski.tailnet.peers`
  runs it there, against that machine's view of the tailnet. The plugin must
  be installed on that host.

### Options

Pass them as JSON after the flavor, as in
`rex block new io.github.rosskukulinski.tailnet.peers '{"refresh":10}'`.

| Option | Default | Meaning |
| --- | --- | --- |
| `tailscale` | found | Path to the `tailscale` CLI |
| `refresh` | `5` | Seconds between status reads |
| `probe` | `true` | Look for Rex servers on the tailnet |
| `probe_every` | `60` | Seconds between looks |
| `mullvad` | `false` | Also list Mullvad exit nodes |
| `demo` | `false` | Show made-up devices instead of your tailnet |

## How it works, and limits

- The block runs inside the Rex server, so it sees the tailnet from that
  server's machine, through that machine's `tailscale` CLI. It doesn't use Rex's
  own built-in Tailscale node, because Rex doesn't expose that node's peer
  list. A machine that only has Rex's built-in Tailscale, with no Tailscale
  installed, can't run this block.
- Callbacks of a Rex block run one at a time, and a command a plugin starts ends
  when the callback that started it returns, so every command here runs to
  completion before the block handles the next key. Status reads take tens of
  milliseconds and the Rex probe at most about 1.5 seconds. Ping and the SSH
  check, which you ask for, can take a few seconds.
- The Rex probe asks every online device for one HTTPS path once a minute.
  Turn it off with `{"probe":false}` if you'd rather it didn't.
- SSH uses your normal `ssh` config. `enter` runs `ssh <device>`, using the
  device's MagicDNS short name.
- Funnel's ingress nodes and other sharee nodes are left out, as
  `tailscale status` leaves them out. So are Mullvad exit nodes, unless you
  pass `{"mullvad":true}`.

## Testing

Three tiers, all in [`tests/`](tests). [`test.yml`](.github/workflows/test.yml)
runs the first two on every push and pull request, and weekly against the
newest Rex preview.

```sh
make test          # lint, unit, installer and integration tests
make integration   # or one of them: lint, unit, install-test, integration
```

That needs `shellcheck`, `python3`, and `luajit` or `lua5.1`. The first run
downloads Rex 1.1.0-preview.3 to `.rex/`, and nothing else uses the network.

- **Unit** (`tests/unit/run.lua`): the plugin's logic in a stock Lua 5.1 or
  LuaJIT, with Rex stubbed out. Covers parsing `tailscale status`, sorting,
  filtering, host matching, Rex detection and the button layout.

  `tests/unit/properties.lua` checks the same logic on thousands of generated
  status documents and host endpoints. It uses a fixed seed;
  `make unit SEED=42` tries another.

  `make unit` runs both files in each interpreter you have, and
  `make unit LUA=lua5.1` in one. `make coverage` runs `run.lua` under
  [luacov](https://github.com/lunarmodules/luacov) and writes a line-by-line
  report to `coverage/`. CI shows the total in the job summary. It covers the
  unit tests only: code that only the integration tests run counts as missed.

- **Integration** (`tests/integration/test_plugin.py`): the plugin in a real,
  headless Rex server, driven the way a client drives it. Tests send key
  presses and taps, and read the screen back as text. Fake `tailscale`, `curl`,
  `rex` and `ssh` programs (`tests/fakes`) serve a fixture tailnet, so it needs no
  network. A second Rex server stands in for a remote Rex host. CI runs it on
  Linux and macOS against Rex 1.1.0-preview.2, preview.3 and the newest
  preview.

  `make integration` runs each test class in its own process, half as many at
  once as you have CPUs. `make integration JOBS=1` runs them one by one, which
  helps if a busy machine makes them flaky. `REX_BIN=/path/to/rex` tests with
  another Rex, 1.1.0-preview.2 or later.

- **Live** (`tests/integration/test_live.py`): the same harness against a real
  tailnet and the real `tailscale` CLI. [`live.yml`](.github/workflows/live.yml)
  joins the runner to a tailnet as an ephemeral `tag:ci` node. It needs a
  Tailscale OAuth client in the `TS_OAUTH_CLIENT_ID` and `TS_OAUTH_SECRET`
  secrets. Run it from any machine on a tailnet with:

  ```sh
  LIVE_TAILNET=1 python3 -m unittest discover -s tests/integration -p 'test_live.py' -v
  ```

`make install-test` tests the installer. `tests/ci/install-rex.sh`
downloads a pinned or current Rex and checks its sha256.

## Not affiliated

This is a personal project. It is not made by, or affiliated with,
Superlogical or Tailscale. Tailscale is a trademark of Tailscale Inc.

## License

MIT
