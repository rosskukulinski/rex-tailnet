"""Live tests: rex-tailnet against a real tailnet, with the real tailscale CLI.

Skipped unless LIVE_TAILNET=1. The live workflow (.github/workflows/live.yml)
joins the runner to a tailnet as an ephemeral, tagged node and then runs:

    LIVE_TAILNET=1 python3 -m unittest discover -s tests/integration -p 'test_live.py' -v

Optional settings:

- LIVE_PING_TARGET: a device's MagicDNS short name that the runner may ping.
- LIVE_REX_HOST: a device's MagicDNS short name that runs Rex with built-in
  Tailscale and that tailnet policy lets the runner reach on port 443. The
  test expects the probe to mark it as a Rex server.

These check what the fakes can't: the real CLI's output, its JSON, real
paths and pings, and a real Rex server answering the probe.
"""

import json
import os
import shutil
import subprocess
import unittest

import test_plugin as tp

LIVE = os.environ.get("LIVE_TAILNET") == "1"


def setUpModule():
    if not LIVE:
        raise unittest.SkipTest("set LIVE_TAILNET=1 to run against a real tailnet")
    tp.setUpModule()


def tearDownModule():
    if LIVE:
        tp.tearDownModule()


def tailscale_status():
    ts = shutil.which("tailscale")
    if not ts:
        raise unittest.SkipTest("no tailscale CLI")
    return json.loads(subprocess.run([ts, "status", "--json"], capture_output=True, text=True, check=True).stdout)


def expected_counts(st):
    online = total = 1  # this device
    for p in (st.get("Peer") or {}).values():
        if p.get("ShareeNode") or "tag:mullvad-exit-node" in (p.get("Tags") or []):
            continue
        total += 1
        online += 1 if p.get("Online") else 0
    return online, total


class TestLive(tp.RexTailnetTest):
    # No options: the plugin finds the real tailscale CLI itself.
    OPTIONS = {"refresh": 2, "probe_every": 5}

    def test_shows_this_tailnet_and_this_device(self):
        st = tailscale_status()
        name = st["CurrentTailnet"]["Name"]
        me = st["Self"]["DNSName"].rstrip(".").split(".")[0]
        b = self.open(dict(self.OPTIONS))
        t = b.wait_text("tailnet " + name, timeout=20)
        row = next(ln for ln in b.screen() if ln.startswith("◆"))
        self.assertEqual(row.split()[1], me, t)
        self.assertIn("this device", row)

    def test_counts_match_the_cli(self):
        st = tailscale_status()
        online, total = expected_counts(st)
        b = self.open(dict(self.OPTIONS))
        # Devices come and go, so allow the count a refresh to settle.
        b.wait_for(lambda t: f"/{total} online" in t, timeout=20, what=f"{total} devices")

    @unittest.skipUnless(os.environ.get("LIVE_PING_TARGET"), "LIVE_PING_TARGET not set")
    def test_ping(self):
        target = os.environ["LIVE_PING_TARGET"]
        b = self.open(dict(self.OPTIONS))
        b.wait_text(target, timeout=20)
        b.filter(target)
        b.type("p")
        b.wait_for(lambda t: "ping       " in t and " via " in t, timeout=20, what="a pong")

    @unittest.skipUnless(os.environ.get("LIVE_REX_HOST"), "LIVE_REX_HOST not set")
    def test_probe_finds_a_real_rex_server(self):
        host = os.environ["LIVE_REX_HOST"]
        b = self.open(dict(self.OPTIONS))
        b.wait_text(host, timeout=20)
        b.filter(host)
        b.wait_for(lambda t: any(ln.split()[1:2] == [host] and ln.rstrip().endswith("rex")
                                 for ln in t.split("\n")), timeout=30, what=f"{host} marked rex")


if __name__ == "__main__":
    unittest.main(verbosity=2)
