"""Integration tests: rex-tailnet running in a real, headless Rex server.

Each run starts two throwaway Rex servers on Unix sockets, with their own
state directories:

- the main server loads tailnet.lua and examples/init.lua;
- a second, plain server stands in for another Rex host.

The plugin is pointed at fake tailscale, curl and rex programs (tests/fakes)
through its block options, and the fakes serve tests/fixtures/status.json. A
fake ssh (tests/fakes/bin) comes first on the PATH of the shells it opens.
So the tests need no tailnet and no network, and run on a stock GitHub runner.

Tests drive blocks the way a client does, and read what they draw:

- stream the block, so that Rex draws it as promptly as it does for an app;
- resize, then `format` to read the screen as text;
- `input` for key presses, and `block.event` mouse events for taps.

Run from the repository root:

    make integration            # downloads a Rex, one process per class
    REX_BIN=/path/to/rex python3 -m unittest discover -s tests/integration -v

REX_BIN defaults to `rex` on PATH. It needs Rex Server 1.1.0-preview.2 or later.
"""

import json
import os
import re
import shutil
import subprocess
import tempfile
import time
import unittest
import uuid

from rex_client import Watcher

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
REX = os.environ.get("REX_BIN", "rex")
FLAVOR = "io.github.rosskukulinski.tailnet.peers"
COLS, ROWS = 110, 30

S = {}  # module state: sockets, directories, server processes


def rex(*args, server=None, check=True, timeout=30, input=None, env=None):
    """Runs the rex CLI against a test server and returns its stdout."""
    cmd = [REX, "--autostart=false", "-S", server or S["sock"], *args]
    e = dict(os.environ, **(env or {}))
    p = subprocess.run(cmd, capture_output=True, text=True, timeout=timeout, input=input, env=e)
    if check and p.returncode != 0:
        raise AssertionError(f"{' '.join(args)} failed ({p.returncode}): {p.stderr.strip() or p.stdout.strip()}")
    return p.stdout


def api(method, payload, server=None):
    out = rex("api", "call", method, json.dumps(payload), server=server)
    return json.loads(out) if out.strip() else {}


def start_server(name, config, extra_env=None):
    d = S["tmp"]
    sock = f"unix://{d}/{name}.sock"
    log = open(os.path.join(d, f"{name}.log"), "w")
    S.setdefault("logs", []).append(log)
    # Like a server that Rex for Mac starts, with no terminal variables, so
    # the plugin can't rely on them.
    env = {k: v for k, v in os.environ.items() if k not in ("TERM", "SHLVL")}
    env.update(extra_env or {})
    proc = subprocess.Popen(
        [REX, "server", "run", "--listen", sock, "--state-dir", os.path.join(d, f"{name}-state"),
         "--config", config, "--restore=false", "--log-level", "debug"],
        stdout=log, stderr=subprocess.STDOUT, env=env)
    deadline = time.time() + 30
    while time.time() < deadline:
        if proc.poll() is not None:
            with open(log.name) as f:
                raise RuntimeError(f"rex server {name} exited: " + f.read()[-2000:])
        p = subprocess.run([REX, "--autostart=false", "-S", sock, "api", "call", "server.version"],
                           capture_output=True, text=True)
        if p.returncode == 0:
            return proc, sock, log.name
        time.sleep(0.2)
    raise RuntimeError(f"rex server {name} did not start")


def too_old(version):
    """Whether `rex version` output names a Rex from before the block API. Unknown formats pass."""
    m = re.match(r"rex v?(\d+)\.(\d+)\.(\d+)(?:-preview\.(\d+))?", version)
    if not m:
        return False
    release = tuple(int(n) for n in m.group(1, 2, 3))
    return release < (1, 1, 0) or (release == (1, 1, 0) and m.group(4) is not None and int(m.group(4)) < 2)


def check_rex_version():
    need = "the integration tests need Rex 1.1.0-preview.2 or later (`make integration` downloads one)"
    try:
        p = subprocess.run([REX, "version"], capture_output=True, text=True, timeout=30)
    except OSError as e:
        raise RuntimeError(f"can't run REX_BIN={REX!r} ({e.strerror}): {need}") from None
    if p.returncode != 0:
        raise RuntimeError(f"`{REX} version` failed ({p.returncode}): {need}")
    if too_old(p.stdout):
        raise RuntimeError(f"{REX} is {p.stdout.splitlines()[0]}: {need}")


def setUpModule():
    check_rex_version()

    # Unix socket paths are limited to about 100 bytes, so keep this short.
    S["tmp"] = tempfile.mkdtemp(prefix="rt", dir="/tmp")
    d = S["tmp"]

    cfg = os.path.join(d, "config")
    os.makedirs(cfg)
    shutil.copy(os.path.join(ROOT, "tailnet.lua"), cfg)
    with open(os.path.join(ROOT, "examples", "init.lua")) as f:
        init = f.read()
    with open(os.path.join(cfg, "init.lua"), "w") as f:
        f.write(init + '\nrex.bind("ctrl+b>t", "tailnet_open")\n')
    S["init"] = os.path.join(cfg, "init.lua")

    fakes = os.path.join(d, "fakes")
    shutil.copytree(os.path.join(ROOT, "tests", "fakes"), fakes)
    shutil.copy(os.path.join(ROOT, "tests", "fixtures", "status.json"), fakes)
    with open(os.path.join(fakes, "rex-hosts.txt"), "w") as f:
        f.write("studio-rex.fixture.ts.net\n")
    with open(os.path.join(fakes, "ssh-rex-hosts.txt"), "w") as f:
        f.write("nas\n")
    S["fakes"] = fakes

    # Splits run `ssh` by name through the account's login shell, and macOS's
    # /etc/zprofile and /etc/profile put /usr/bin first on PATH. So the fake ssh
    # goes on PATH in the profiles read after those, in a home of its own.
    home = os.path.join(d, "home")
    os.makedirs(home)
    for profile in (".profile", ".zprofile"):
        with open(os.path.join(home, profile), "w") as f:
            f.write(f'PATH="{fakes}/bin:$PATH"\nexport PATH\n')

    empty = os.path.join(d, "empty.lua")
    open(empty, "w").close()
    S["proc2"], S["sock2"], S["log2"] = start_server("host2", empty, {"REX_TEST_MARKER": "second-server"})
    S["proc"], S["sock"], S["log"] = start_server("main", S["init"], {"HOME": home})

    # The second server is a Rex host that the fixture's build-01 matches by label.
    api("hosts.put", {"host": {"label": "build-01", "endpoints": [S["sock2"]]}})


def tearDownModule():
    for k in ("proc", "proc2"):
        p = S.get(k)
        if p:
            p.terminate()
            try:
                p.wait(10)
            except subprocess.TimeoutExpired:
                p.kill()
    for f in S.get("logs", []):
        f.close()
    if os.environ.get("KEEP_TMP"):
        print("kept", S["tmp"])
    else:
        shutil.rmtree(S["tmp"], ignore_errors=True)


def fake_options(**extra):
    o = {
        "tailscale": os.path.join(S["fakes"], "tailscale"),
        "curl": os.path.join(S["fakes"], "curl"),
        "rex": os.path.join(S["fakes"], "rex"),
        "refresh": 1,
        "probe_every": 2,
    }
    o.update(extra)
    return o


def serve_status(status):
    """Makes the fake tailscale serve this status, swapped in whole because blocks keep reading it."""
    path = os.path.join(S["fakes"], "status.json")
    with open(path + ".new", "w") as f:
        json.dump(status, f)
    os.replace(path + ".new", path)


def calls():
    try:
        with open(os.path.join(S["fakes"], "calls.log")) as f:
            return f.read()
    except FileNotFoundError:
        return ""


class Block:
    """A tailnet block in its own session, and helpers to drive and read it."""

    def __init__(self, options=None, cols=COLS, rows=ROWS):
        self.session = "t-" + uuid.uuid4().hex[:8]
        created = json.loads(rex("new", self.session, "--json"))
        self.session_id = created["session_id"]
        self.anchor = created["initial_windows"][0]["block_ids"][0]
        self.opened = time.time()
        out = rex("block", "new", "-s", self.session, "-b", self.anchor, FLAVOR,
                  json.dumps(options if options is not None else fake_options()))
        self.id = out.strip().splitlines()[-1]
        self.watcher = Watcher(S["sock"], self.session_id, self.id)
        self.resize(cols, rows)

    def resize(self, cols, rows):
        self.cols, self.rows = cols, rows
        rex("block", "call", "-b", self.id, "resize", json.dumps({"columns": cols, "rows": rows}))

    def screen(self):
        out = json.loads(rex("block", "call", "-b", self.id, "format", '{"format":"text"}'))
        return [line.rstrip() for line in out["content"].split("\n")]

    def text(self):
        return "\n".join(self.screen())

    def wait_for(self, pred, timeout=10, what="condition"):
        deadline = time.time() + timeout
        last = ""
        while time.time() < deadline:
            last = self.text()
            if pred(last):
                return last
            time.sleep(0.2)
        raise AssertionError(f"timed out waiting for {what}. Screen:\n{last}")

    def wait_text(self, s, timeout=10):
        return self.wait_for(lambda t: s in t, timeout, repr(s))

    def ready(self):
        return self.wait_text("tailnet example.com")

    def key(self, *parts):
        """Each part is a key name, or text when it is a str wrapped in a list."""
        ps = []
        for p in parts:
            ps.append({"text": p[0]} if isinstance(p, list) else {"key": p})
        rex("block", "call", "-b", self.id, "input", json.dumps({"parts": ps}))
        time.sleep(0.3)

    def type(self, text):
        rex("block", "call", "-b", self.id, "input", json.dumps({"parts": [{"text": text}]}))
        time.sleep(0.3)

    def tap(self, x, y):
        """Taps the cell in column x, row y, counted from 1 as on screen."""
        for action in ("press", "release"):
            api("block.event", {"session_id": self.session_id, "block_id": self.id, "event": {
                "type": "mouse", "payload": {"action": action, "button": "left", "x": x - 1, "y": y - 1}}})
        time.sleep(0.4)

    def row_of(self, name):
        for i, line in enumerate(self.screen(), start=1):
            cells = line.split()
            if len(cells) >= 2 and cells[1] == name:
                return i
        raise AssertionError(f"no row for {name}:\n{self.text()}")

    def filter(self, text):
        self.type("/")
        self.wait_text("Filter devices")
        rex("block", "call", "-b", self.id, "input",
            json.dumps({"parts": [{"key": "ctrl+u"}, {"text": text}, {"key": "enter"}]}))
        self.wait_text("filter " + text)

    def blocks(self):
        return json.loads(rex("block", "ls", "-s", self.session, "--json"))["blocks"]

    def close(self):
        self.watcher.close()
        rex("kill", self.session, check=False)


def reset_hosts():
    """Leaves only build-01 in the host list, so tests don't see each other's hosts."""
    hosts = api("hosts.list", {}).get("hosts") or {}
    entries = list(hosts.values()) if isinstance(hosts, dict) else hosts
    for h in entries:
        if h.get("label") != "build-01":
            api("hosts.remove", {"id": h["id"]})


class RexTailnetTest(unittest.TestCase):
    def setUp(self):
        self.b = None
        reset_hosts()

    def tearDown(self):
        if self.b:
            self.b.close()

    def open(self, options=None, cols=COLS, rows=ROWS):
        self.b = Block(options, cols, rows)
        return self.b


class TestRegistration(RexTailnetTest):
    def test_block_type_is_offered(self):
        types = json.loads(rex("block", "types", "--json"))
        flavors = [f["flavor"] for c in types["creators"] for f in c["flavors"]]
        self.assertIn(FLAVOR, flavors)

    def test_config_loads_without_errors(self):
        p = subprocess.run([REX, "config", "check"], capture_output=True, text=True,
                           env=dict(os.environ, REX_CONFIG=S["init"]))
        self.assertEqual(p.returncode, 0, p.stdout + p.stderr)
        self.assertIn("plugins: 1", p.stdout)
        self.assertIn("actions: 1", p.stdout)
        self.assertNotRegex(p.stdout + p.stderr, r"(?m)^(error|warning)")

    def test_plugin_declares_no_unsupported_fields(self):
        # Rex warns about fields and keys it doesn't know, which is how a change
        # in the experimental API usually shows up.
        with open(S["log"]) as f:
            log = f.read()
        for line in log.splitlines():
            if "plugin=tailnet" in line:
                self.assertNotIn("not supported", line)
                self.assertNotIn("is ignored", line)


class TestRendering(RexTailnetTest):
    def test_header_counts_devices_and_hides_sharee_and_mullvad(self):
        b = self.open()
        t = b.ready()
        self.assertIn("6/8 online", t)
        self.assertNotIn("funnel-ingress-node", t)
        self.assertNotIn("us-sea-wg-001", t)

    def test_mullvad_option_lists_mullvad_nodes(self):
        b = self.open(fake_options(mullvad=True))
        t = b.ready()
        self.assertIn("7/9 online", t)
        self.assertIn("us-sea-wg-001", t)

    def test_rows_are_ordered_and_show_paths(self):
        b = self.open()
        b.ready()
        lines = b.screen()
        order = [ln.split()[1] for ln in lines if ln[:1] in ("◆", "●", "○")]
        self.assertEqual(order, ["runner", "build-01", "edge", "nas", "studio", "studio-rex", "bob-laptop", "old-ipad"])
        row = {ln.split()[1]: ln for ln in lines if ln[:1] in ("◆", "●", "○")}
        self.assertTrue(row["runner"].startswith("◆"))
        self.assertIn("this device", row["runner"])
        self.assertIn("direct", row["studio"])
        self.assertIn("relay sea", row["build-01"])
        self.assertIn("peer relay", row["edge"])
        self.assertIn("idle", row["studio-rex"])
        self.assertRegex(row["bob-laptop"], r"offline \d+d")
        self.assertTrue(row["old-ipad"].startswith("○"))

    def test_wide_layout_has_every_column_and_one_button_row(self):
        b = self.open()
        t = b.ready()
        for col in ("device", "owner", "os", "address", "path", "traffic", "rex"):
            self.assertIn(col, b.screen()[1])
        self.assertIn("⏎ ssh", b.screen()[-1])
        self.assertIn("y copy", b.screen()[-1])
        self.assertIn("100.64.0.12", t)

    def test_phone_layout_keeps_the_rex_column_and_wraps_buttons(self):
        b = self.open(cols=46, rows=20)
        b.wait_text("rex  ")
        lines = b.screen()
        self.assertTrue(all(len(ln) <= 46 for ln in lines), "\n".join(lines))
        self.assertIn("rex", lines[1].split())
        self.assertNotIn("owner", lines[1])
        b.wait_for(lambda t: any(ln.split()[1:2] == ["studio-rex"] and ln.rstrip().endswith("rex")
                                 for ln in t.split("\n")), what="studio-rex marked rex")
        self.assertIn("ssh", lines[-2])
        self.assertIn("copy", lines[-1])
        self.assertNotIn("⏎", lines[-2])

    def test_demo_mode_needs_no_tailscale(self):
        b = self.open({"demo": True})
        t = b.wait_text("tailnet example.com")
        self.assertIn("workstation", t)
        self.assertIn("studio-rex", t)


class TestFirstDraw(RexTailnetTest):
    def test_shows_the_tailnet_within_300_ms_of_opening(self):
        # The best of a few opens, so that a busy machine doesn't fail this. A
        # draw that waits for a timer is late every time.
        times = []
        for _ in range(5):
            b = self.open()
            while "6/8 online" not in b.text() and time.time() - b.opened < 5:
                time.sleep(0.01)
            times.append(time.time() - b.opened)
            if times[-1] < 0.3:
                return
            b.close()
        self.fail(f"the tailnet took {', '.join(f'{t:.2f}' for t in times)} s to show")

    def test_header_has_no_counts_before_the_first_read(self):
        slow = os.path.join(S["tmp"], "slow-tailscale")
        with open(slow, "w") as f:
            f.write(f'#!/bin/sh\nsleep 1\nexec "{S["fakes"]}/tailscale" "$@"\n')
        os.chmod(slow, 0o755)
        b = self.open(fake_options(tailscale=slow))
        headers = []
        while not headers or ("6/8 online" not in headers[-1] and time.time() - b.opened < 10):
            headers.append(b.screen()[0])
        self.assertEqual(headers[0], "reading tailnet…")
        self.assertIn("6/8 online", headers[-1])
        self.assertFalse([h for h in headers if "0/0" in h])


class TestRexDiscovery(RexTailnetTest):
    def test_probe_marks_rex_servers_and_pins_addresses(self):
        b = self.open()
        b.ready()
        b.wait_for(lambda t: any(ln.split()[1:2] == ["studio-rex"] and ln.rstrip().endswith("rex")
                                 for ln in t.split("\n")), what="studio-rex marked rex")
        c = calls()
        self.assertIn("--resolve studio-rex.fixture.ts.net:443:100.64.0.13", c)
        self.assertIn("https://studio-rex.fixture.ts.net/api/control", c)
        self.assertNotIn("https://bob-laptop", c, "offline devices aren't probed")
        self.assertNotIn("https://runner", c, "this device isn't probed")

    def test_probe_can_be_turned_off(self):
        open(os.path.join(S["fakes"], "calls.log"), "w").close()
        b = self.open(fake_options(probe=False))
        b.ready()
        time.sleep(3)
        self.assertNotIn("curl", calls())

    def test_hosts_in_the_host_list_are_starred(self):
        b = self.open()
        b.wait_text("★ build-01")

    def test_rex_only_shows_rex_servers(self):
        b = self.open()
        b.wait_text("★ build-01")
        b.wait_for(lambda t: "studio-rex" in t and " rex" in t)
        b.type("R")
        t = b.wait_text("rex only")
        names = [ln.split()[1] for ln in b.screen() if ln[:1] in ("◆", "●", "○")]
        self.assertEqual(sorted(names), ["build-01", "studio-rex"])


class TestKeys(RexTailnetTest):
    def test_moving_and_details(self):
        b = self.open()
        b.ready()
        b.type("i")
        b.wait_text("name       runner.fixture.ts.net")
        b.type("j")
        b.wait_text("name       build-01.fixture.ts.net")
        b.key("down")
        b.wait_text("name       edge.fixture.ts.net")
        b.type("k")
        b.wait_text("name       build-01.fixture.ts.net")
        b.type("G")
        b.wait_text("name       old-ipad.fixture.ts.net")
        b.type("g")
        b.wait_text("name       runner.fixture.ts.net")
        b.type("i")
        b.wait_for(lambda t: "name       " not in t, what="details hidden")

    def test_details_describe_the_device(self):
        b = self.open()
        b.ready()
        b.filter("nas")
        b.type("i")
        t = b.wait_text("name       nas.fixture.ts.net")
        self.assertIn("tags       tag:server", t)
        self.assertIn("path       direct 192.168.1.40:41641", t)
        self.assertIn("offers exit node", t)

    def test_filter_and_clear(self):
        b = self.open()
        b.ready()
        b.filter("studio")
        names = [ln.split()[1] for ln in b.screen() if ln[:1] in ("◆", "●", "○")]
        self.assertEqual(names, ["studio", "studio-rex"])
        b.key("escape")
        b.wait_for(lambda t: "filter studio" not in t and "old-ipad" in t, what="filter cleared")

    def test_hide_offline(self):
        b = self.open()
        b.ready()
        b.type("o")
        t = b.wait_text("hiding offline")
        self.assertNotIn("bob-laptop", t)
        b.type("o")
        b.wait_text("bob-laptop")

    def test_ping_shows_latency_and_sets_term(self):
        b = self.open()
        b.ready()
        b.filter("studio")
        b.type("p")
        b.wait_text("ping       3ms via 192.168.1.41:41641")
        ping_calls = [ln for ln in calls().splitlines() if ln.startswith("tailscale ") and " ping -c 1 " in ln]
        self.assertTrue(ping_calls)
        # macOS's Tailscale binary only acts as a CLI with TERM set, and the
        # server here runs without one.
        ts_calls = [ln for ln in calls().splitlines() if ln.startswith("tailscale")]
        self.assertTrue(ts_calls)
        self.assertTrue(all("TERM=dumb" in ln for ln in ts_calls), ts_calls[:3])

    def test_copy(self):
        b = self.open()
        b.ready()
        b.filter("studio")
        b.type("y")
        b.wait_text("copied studio.fixture.ts.net")

    def test_q_closes_the_block(self):
        b = self.open()
        b.ready()
        b.type("q")
        deadline = time.time() + 10
        while time.time() < deadline:
            if b.id not in [x["block_id"] for x in b.blocks()]:
                return
            time.sleep(0.2)
        self.fail("block still open after q")


class TestTouch(RexTailnetTest):
    def test_tap_selects_then_toggles_details(self):
        b = self.open()
        b.ready()
        y = b.row_of("nas")
        b.tap(5, y)
        self.assertNotIn("name       ", b.text())
        b.tap(5, y)
        b.wait_text("name       nas.fixture.ts.net")
        b.tap(5, y)
        b.wait_for(lambda t: "name       " not in t, what="details hidden")

    def test_buttons_run_their_actions(self):
        b = self.open(cols=46, rows=24)
        b.ready()
        lines = b.screen()
        bar = len(lines) - 1  # the last button row, counted from 0
        off = lines[bar].index("offline")
        b.tap(off + 2, bar + 1)
        b.wait_for(lambda t: "bob-laptop" not in t, what="offline devices hidden")
        info = lines[bar - 1].index("info")
        b.tap(info + 2, bar)
        b.wait_text("name       runner.fixture.ts.net")

    def test_tapping_the_header_opens_the_filter(self):
        b = self.open()
        b.ready()
        b.tap(3, 1)
        b.wait_text("Filter devices")


class TestOpening(RexTailnetTest):
    def test_enter_opens_ssh_in_a_split(self):
        b = self.open()
        b.ready()
        b.filter("studio")
        b.key("enter")
        deadline = time.time() + 10
        ssh = None
        while time.time() < deadline and not ssh:
            ssh = next((x for x in b.blocks() if x.get("label") == "studio"), None)
            time.sleep(0.2)
        self.assertIsNotNone(ssh, "no ssh block")
        self.assertEqual(ssh["flavor"], "com.superlogical.terminal.shell")
        # The fake ssh prints its arguments and waits. Rex closes the block of a
        # command that takes more than about half a second to fail, as the real
        # ssh does when a name lookup is slow, perhaps before this reads it.
        rex("block", "call", "-b", ssh["block_id"], "resize", '{"columns":100,"rows":6}')
        deadline = time.time() + 10
        out = ""
        while time.time() < deadline:
            out = json.loads(rex("block", "call", "-b", ssh["block_id"], "format", "{}"))["content"]
            if "fake ssh: " in out:
                break
            time.sleep(0.3)
        self.assertIn("fake ssh: [studio]", out)

    def test_r_opens_a_shell_on_a_rex_host(self):
        b = self.open()
        b.wait_text("★ build-01")
        b.filter("build-01")
        b.type("r")
        b.wait_text("opened a shell on Rex host build-01", timeout=20)
        remote = next(x for x in b.blocks() if x.get("label") == "build-01")
        rex("block", "call", "-b", remote["block_id"], "resize", '{"columns":80,"rows":6}')
        time.sleep(1)
        rex("block", "call", "-b", remote["block_id"], "write", json.dumps({"data": "echo marker=$REX_TEST_MARKER\r"}))
        deadline = time.time() + 10
        while time.time() < deadline:
            out = json.loads(rex("block", "call", "-b", remote["block_id"], "format", "{}"))["content"]
            if "marker=second-server" in out:
                return
            time.sleep(0.3)
        self.fail("the shell didn't run on the second server:\n" + out)

    def test_a_adds_a_host_after_checking_over_ssh(self):
        b = self.open()
        b.ready()
        b.filter("nas")
        b.type("a")
        b.wait_text("added Rex host nas", timeout=15)
        hosts = api("hosts.list", {})["hosts"]
        entries = hosts.values() if isinstance(hosts, dict) else hosts
        nas = [h for h in entries if h["label"] == "nas"]
        self.assertEqual(len(nas), 1, hosts)
        self.assertEqual(nas[0]["endpoints"], ["ssh://nas"])
        self.assertIn("rex --autostart=false --timeout 8s -S ssh://nas api call server.version", calls())
        b.wait_text("★ nas")

    def test_r_reports_a_device_without_rex(self):
        b = self.open()
        b.ready()
        b.filter("edge")
        b.type("r")
        b.wait_text("no Rex server found on edge", timeout=15)

    def test_a_name_that_ssh_would_read_as_an_option_is_refused(self):
        # A copy of the fakes, with one device that has no MagicDNS name.
        fakes = os.path.join(S["tmp"], "fakes-option")
        shutil.copytree(S["fakes"], fakes, ignore=shutil.ignore_patterns("calls.log"))
        with open(os.path.join(fakes, "status.json"), "w") as f:
            json.dump({"BackendState": "Running", "CurrentTailnet": {"Name": "example.com"}, "Peer": {
                "nodekey:odd": {"HostName": "-oProxyCommand=x", "DNSName": "", "Online": True}}}, f)
        b = self.open(fake_options(**{t: os.path.join(fakes, t) for t in ("tailscale", "curl", "rex")}))
        b.ready()
        before = len(b.blocks())
        for press in (lambda: b.key("enter"), lambda: b.type("r")):
            press()
            b.wait_text("can't use SSH with -oProxyCommand=x")
            b.wait_for(lambda t: "can't use SSH" not in t, what="message gone")
        self.assertEqual(len(b.blocks()), before)
        with open(os.path.join(fakes, "calls.log")) as f:
            self.assertNotIn("ssh://", f.read())


class TestFailures(RexTailnetTest):
    def test_missing_tailscale(self):
        b = self.open(fake_options(tailscale="/nonexistent/tailscale"))
        t = b.wait_text("tailscale CLI not found at /nonexistent/tailscale")
        self.assertNotIn("0/0 online", t)

    def test_tailscale_failure_is_shown(self):
        flag = os.path.join(S["fakes"], "fail")
        open(flag, "w").close()
        try:
            b = self.open()
            b.wait_text("tailscale status failed")
            self.assertIn("backend not running", b.text())
            self.assertNotIn("0/0 online", b.text())
        finally:
            os.remove(flag)
        b.wait_text("6/8 online", timeout=10)

    def test_logged_out_is_shown_until_tailscale_runs(self):
        with open(os.path.join(ROOT, "tests", "fixtures", "status.json")) as f:
            fixture = json.load(f)
        self.addCleanup(serve_status, fixture)
        serve_status(dict(
            fixture, BackendState="NeedsLogin", Peer=None, User=None, CurrentTailnet=None,
            Self=dict(fixture["Self"], Online=False)))
        b = self.open()
        t = b.wait_text("Tailscale is logged out (NeedsLogin). Run `tailscale up` on this machine.")
        self.assertIn("0/1 online", t)
        self.assertNotIn("1/1 online", t)
        serve_status(fixture)
        t = b.wait_text("6/8 online")
        self.assertNotIn("logged out", t)


class TestAction(RexTailnetTest):
    def test_open_tailnet_beside_a_pane(self):
        self.b = Block()
        before = len(self.b.blocks())
        api("client.action", {"action": "tailnet_open", "session_id": self.b.session_id, "block_id": self.b.anchor})
        blocks = self.b.blocks()
        self.assertEqual(len(blocks), before + 1)
        self.assertEqual(sum(1 for x in blocks if x["flavor"] == FLAVOR), 2)

    def test_open_tailnet_without_a_session(self):
        before = rex("ls")
        api("client.action", {"action": "tailnet_open"})
        after = rex("ls")
        new = [ln.split()[0] for ln in after.splitlines()[1:] if ln not in before.splitlines()]
        self.assertIn("Tailnet", new)
        rex("kill", "Tailnet", check=False)


if __name__ == "__main__":
    unittest.main(verbosity=2)
