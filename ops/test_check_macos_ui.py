#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Self-tests for ops/check-macos-ui.swift process isolation (SG-010)."""
from __future__ import annotations

import os
import shutil
import subprocess
import sys
import unittest
from pathlib import Path

OPS_DIR = Path(__file__).resolve().parent
SCRIPT = OPS_DIR / "check-macos-ui.swift"


class CheckMacOSUIProcessIsolationTests(unittest.TestCase):
    @unittest.skipUnless(sys.platform == "darwin" and shutil.which("swift"), "macOS Swift toolchain required")
    def test_process_isolation_self_test_passes(self) -> None:
        sdk = subprocess.check_output(
            ["xcrun", "--sdk", "macosx", "--show-sdk-path"],
            text=True,
        ).strip()
        env = dict(os.environ)
        env["SDKROOT"] = sdk
        res = subprocess.run(
            ["swift", str(SCRIPT), "--self-test"],
            env=env,
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(res.returncode, 0, f"stdout={res.stdout}\nstderr={res.stderr}")
        self.assertIn("PASS", res.stdout)


if __name__ == "__main__":
    unittest.main()
