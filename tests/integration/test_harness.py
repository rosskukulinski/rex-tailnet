"""Tests of the integration harness itself. These start no Rex server."""

import contextlib
import io
import os
import tempfile
import unittest

import parallel
import test_plugin as tp


class TestHarness(unittest.TestCase):
    def test_rex_versions(self):
        for v in ("1.0.1", "1.0.9-preview.9", "1.1.0-preview.1"):
            self.assertTrue(tp.too_old(f"rex {v}\ncommit: abc"), v)
        for v in ("1.1.0-preview.2", "1.1.0-preview.10", "1.1.0", "1.2.0-preview.1", "2.0.0", "dev"):
            self.assertFalse(tp.too_old(f"rex {v}\ncommit: abc"), v)

    def test_parallel_reports_the_class_that_fails(self):
        with tempfile.TemporaryDirectory() as d:
            with open(os.path.join(d, "sample.py"), "w") as f:
                f.write("import unittest\n"
                        "class Good(unittest.TestCase):\n    def test(self): pass\n"
                        "class Bad(unittest.TestCase):\n    def test(self): self.fail('on purpose')\n")
            out = io.StringIO()
            with contextlib.redirect_stdout(out):
                failed = parallel.run(["sample.Good", "sample.Bad"], 2, path=d)
        self.assertEqual(failed, ["sample.Bad"])
        self.assertIn("=== sample.Good: ok", out.getvalue())
        self.assertIn("on purpose", out.getvalue())


if __name__ == "__main__":
    unittest.main(verbosity=2)
