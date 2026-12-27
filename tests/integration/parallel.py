"""Runs the integration tests with one process per test class.

    REX_BIN=/path/to/rex python3 tests/integration/parallel.py [JOBS]

`make integration` calls this. Each process has its own temporary directory
and Rex servers, so classes don't affect each other. JOBS is how many run at
once, by default half the CPUs because each starts two servers and the tests
have some fixed sleeps. Exits 1 if any class fails.
"""

import os
import subprocess
import sys
import time
import unittest
from concurrent.futures import ThreadPoolExecutor, as_completed

HERE = os.path.dirname(os.path.abspath(__file__))


def class_names(suite):
    """The "module.Class" names of the tests in a suite, in order, once each."""
    names = []
    for t in suite:
        found = class_names(t) if isinstance(t, unittest.TestSuite) else [t.id().rsplit(".", 1)[0]]
        names += [n for n in found if n not in names]
    return names


def run_class(name, path):
    start = time.time()
    env = dict(os.environ, PYTHONPATH=path)
    p = subprocess.run([sys.executable, "-m", "unittest", "-v", name], env=env,
                       stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    return p.returncode, p.stdout, time.time() - start


def run(names, jobs, path=HERE):
    """Runs the classes, printing each one's output when it ends. Returns those that failed."""
    failed = []
    with ThreadPoolExecutor(jobs) as pool:
        futures = {pool.submit(run_class, n, path): n for n in names}
        for f in as_completed(futures):
            code, out, seconds = f.result()
            print(f"=== {futures[f]}: {'FAILED' if code else 'ok'} in {seconds:.0f}s\n{out}", flush=True)
            if code:
                failed.append(futures[f])
    return sorted(failed)


def main():
    jobs = int(sys.argv[1]) if len(sys.argv) > 1 else max(1, (os.cpu_count() or 2) // 2)
    loader = unittest.TestLoader()
    names = class_names(loader.discover(HERE))
    if loader.errors:
        sys.exit("\n".join(loader.errors))

    # Once here, or every class would report it.
    import test_plugin
    try:
        test_plugin.check_rex_version()
    except RuntimeError as e:
        sys.exit(f"error: {e}")

    failed = run(names, jobs)
    if failed:
        sys.exit(f"{len(failed)} of {len(names)} test classes failed: {', '.join(failed)}")
    print(f"all {len(names)} test classes passed")


if __name__ == "__main__":
    main()
