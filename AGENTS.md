# Working on rex-tailnet

Notes for agents (and people) changing this repo. The README covers what the
plugin does and how it's used. The whole plugin is one Lua file, `tailnet.lua`,
written against the custom block API that Rex Server **1.1.0-preview.2**
introduced. That API is experimental and undocumented, so most work here is
keeping the plugin correct against it, with the tests as the record of what
the API does. The repo is a personal project, not affiliated with Superlogical
or Tailscale.

## Build and test

CI is `.github/workflows/test.yml`, on every push to `main` and every pull
request (and weekly against the newest Rex preview). Its steps call the same
make targets, so change a command in the `Makefile`, not in the workflow. Run
this from the repository root before you push:

```sh
make test
```

| Target | Covers |
| --- | --- |
| `make lint` | `shellcheck` on the shell scripts. List new ones in the `Makefile`. |
| `make unit` | The plugin's logic and the property tests, in `lua5.1` and `luajit`, whichever you have (brew: luajit). CI runs both. `SEED=42` tries another seed. |
| `make install-test` | `install.sh`. |
| `make integration` | The plugin in a real Rex, one process per test class. |
| `make test` | All of the above. |
| `make coverage` | Unit test coverage. Needs luajit, git and, the first time, network. |

- Job `lint, unit and install tests` runs all but `make integration`. Its
  summary shows the unit test coverage of `tailnet.lua`, and the
  `unit-coverage` artifact is the line-by-line report. There is no minimum,
  and code that only the integration tests run counts as missed. Job
  `integration (<os>, Rex <version>)` runs `make integration` on Ubuntu and
  macOS against Rex 1.1.0-preview.2, 1.1.0-preview.3 and the newest `preview`.
  The `preview` jobs are `continue-on-error`: a red one means Rex changed, and
  doesn't block a merge, but say so in the PR if you see it.
- The integration suite needs a **preview** Rex, and stops with one error on
  anything older than 1.1.0-preview.2, such as a stable `rex` (1.0.x).
  `make integration` downloads 1.1.0-preview.3 to `.rex/` once. To test another
  version, get it with `tests/ci/install-rex.sh 1.1.0-preview.2 /tmp/rex-p2`,
  which prints the binary's path, and pass that as `REX_BIN`.
- The suite needs no tailnet or network: each class starts two throwaway Rex
  servers under `/tmp/rt*` with fake `tailscale`, `curl`, `rex` and `ssh`
  programs.
  `JOBS` sets how many classes run at once (default: half the CPUs). The tests
  have fixed sleeps, so try `make integration JOBS=1` before you call a failure
  real. To run one test:
  `REX_BIN=.rex/1.1.0-preview.3/rex PYTHONPATH=tests/integration python3 -m unittest -v test_plugin.TestKeys`
- What gates a merge: the `main` ruleset requires one status check,
  `agent-dispatch/merge-gate`. It goes green only after the reviewer agent
  approves and the `test.yml` jobs are green, so treat `lint, unit and
  install tests` and every pinned `integration` job as required.
- `live.yml` (`tests/integration/test_live.py`) runs the harness against a
  real tailnet. It is opt-in (`workflow_dispatch`, or weekly once the
  `LIVE_ENABLED` variable is `true`) and needs Tailscale OAuth secrets, so
  agents don't run it. If your change touches how real `tailscale status`
  JSON, `tailscale ping` or the HTTPS Rex probe is read, say in the PR that
  it needs a live run.

## Layout

- `tailnet.lua`: the plugin. It returns an `_internal` table for the unit
  tests; Rex ignores what a plugin module returns.
- `examples/init.lua`: the lines `install.sh` appends to a user's `init.lua`,
  including the `tailnet_open` action. The integration tests load it too.
- `install.sh`: the `curl | sh` installer, POSIX sh, tested by
  `tests/test_install.sh` with `env -i` and `PATH=/usr/bin:/bin`.
- `tests/unit/run.lua`: pure logic under a stub `rex` global, stock Lua 5.1.
  `coverage.sh` beside it runs the same tests under a pinned luacov.
- `tests/unit/properties.lua`: checks on generated status documents and host
  endpoints, from a fixed seed. A new status field that the plugin reads
  belongs in its generator too.
- `tests/unit/stub.lua`: the stub `rex` that both load.
- `tests/integration/test_plugin.py`: drives real blocks through the `rex`
  CLI (`format` reads the screen as text, `input` sends keys, `block.event`
  taps). `tests/fakes/` and `tests/fixtures/status.json` stand in for the
  tailnet. `test_live.py` reuses the harness against a real one.
  `parallel.py` is the one-process-per-class runner, and `test_harness.py`
  tests it and the Rex version check.
- `tests/integration/rex_client.py`: a small client that streams a block, so
  the harness's blocks count as watched (see below).
- `tests/ci/install-rex.sh`: pinned Rex downloads, sha256-checked. Supporting
  a new preview means adding its commit and hashes there and to the matrix.

## Things to get right

- **The block API is preview-only and undocumented.** `rex.block_type`,
  `rex.tui`, `rex.session.*`, `rex.exec` and `rex.call` exist only in Rex
  Server 1.1.0-preview.2 and later. Don't work from memory of it: check a
  method with `rex api describe <method>` (for example `session.create`)
  against a preview server, and keep the plugin working on preview.2 and
  preview.3, the versions in the matrix. Rex logs `not supported` / `is
  ignored` for fields it doesn't know, and
  `test_plugin_declares_no_unsupported_fields` fails on them.
- **`initial_windows` items take `window_label`** (and `layout`), with no
  other fields allowed; `label` is the session's own label in
  `rex.session.create{label=...}` and a block's label inside a layout.
  `rex.session.new_window` also takes `window_label`. `examples/init.lua`
  currently passes `label` inside `initial_windows`, which the server does
  not use; don't copy that pattern.
- **Callbacks run one at a time and commands can't outlive them.** Everything
  goes through `rex.exec(argv)`, which waits, and a command started in a
  callback is killed when the callback returns, so nothing can be polled
  across callbacks. Keep commands short (status reads take milliseconds, the
  probe at most ~1.5 s) and don't add background work.
- **Rex draws unwatched blocks about once a second** (preview.3 and later),
  whatever `self:redraw()` or a timer asks for. A block is watched while a
  client streams its data, as the apps do and the `rex` CLI doesn't. Time
  drawing through the harness's `Block`, which watches its block, not with
  bare CLI calls.
- **`rex.call` and `rex.session.*` return `nil, err`**, and they can't run
  inside `pcall`. Check the result and report failures with `flash(...)`.
- **The server has no `TERM` or `SHLVL`** when Rex for Mac starts it, and the
  macOS Tailscale binary then launches the GUI instead of acting as a CLI.
  `tailnet.lua` runs `tailscale` through `/bin/sh -c 'TERM=${TERM:-dumb} ...'`
  for that reason, and `tests/fakes/tailscale` refuses to run without those
  variables. Keep both.
- **Commands are argv lists, never shell strings.** Device names and labels
  come from the tailnet; pass them as separate arguments to `rex.exec` and
  use `shell_quote` only where a string is unavoidable.
- **Unit tests run in stock Lua 5.1 and LuaJIT.** No `goto`, no `//`, no
  `utf8` library, no 5.3-only string functions. When `tailnet.lua` starts
  using a new `rex.*` function, the stub in `tests/unit/stub.lua` needs it too.
- **Screen tests are positional.** `row_of`, the column checks and the phone
  layout test read the drawn text, so changing columns, widths or the button
  bar means updating those assertions (and `tests/fixtures/status.json` if a
  new field is read) in the same PR.

## Definition of done

- `make test` passes locally, and the PR body says which targets you ran and
  with which Rex version.
- Behaviour changes come with tests: pure logic in `tests/unit/run.lua`,
  anything that draws or calls Rex in `tests/integration/test_plugin.py`.
- `shellcheck` is clean; no `.pyc` or `__pycache__` files added.
- No secrets, tailnet names or private hostnames. Docs and fixtures use
  `example.com` / `fixture.ts.net`.
- A small, focused diff that matches the surrounding style; README updated
  when keys, options or install steps change.
