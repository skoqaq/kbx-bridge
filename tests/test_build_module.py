#!/usr/bin/env python3
"""Unit tests for scripts/build-module.py."""

from __future__ import annotations

import importlib.util
import unittest
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
BUILD_SCRIPT = ROOT / "scripts" / "build-module.py"
MODULE_DIR = ROOT / "module"

spec = importlib.util.spec_from_file_location("build_module", BUILD_SCRIPT)
assert spec is not None and spec.loader is not None
build_module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(build_module)


class BuildModuleTests(unittest.TestCase):
    def test_reads_version_from_module_prop(self) -> None:
        version = build_module.read_version(MODULE_DIR / "module.prop")
        self.assertRegex(version, r"^v\d+\.\d+\.\d+$")

    def test_builds_valid_module_zip_with_lf_and_modes(self) -> None:
        build_module.main()
        version = build_module.read_version(MODULE_DIR / "module.prop")
        out_zip = ROOT / "dist" / f"kbx-bridge-{version}.zip"
        self.assertTrue(out_zip.is_file(), f"missing {out_zip}")

        expected_files = {"module.prop", "service.sh", "customize.sh", "uninstall.sh"}
        with zipfile.ZipFile(out_zip, "r") as zf:
            names = set(zf.namelist())
            self.assertEqual(names, expected_files)
            for info in zf.infolist():
                data = zf.read(info.filename)
                self.assertNotIn(b"\r\n", data, f"CRLF found in {info.filename}")
                mode = (info.external_attr >> 16) & 0o777
                if info.filename.endswith(".sh"):
                    self.assertEqual(mode, 0o755, f"expected 0755 for {info.filename}")
                else:
                    self.assertEqual(mode, 0o644, f"expected 0644 for {info.filename}")


if __name__ == "__main__":
    unittest.main()
