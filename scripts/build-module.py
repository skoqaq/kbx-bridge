#!/usr/bin/env python3
"""Package module/ into dist/kbx-bridge-<version>.zip with LF line endings and proper POSIX modes."""

from __future__ import annotations

import re
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
MODULE_DIR = ROOT / "module"
DIST_DIR = ROOT / "dist"


def read_version(module_prop: Path) -> str:
    for line in module_prop.read_text(encoding="utf-8").splitlines():
        m = re.match(r"^version=(.+)$", line.strip())
        if m:
            return m.group(1).strip()
    return "v0.0.0"


def main() -> None:
    version = read_version(MODULE_DIR / "module.prop")
    DIST_DIR.mkdir(parents=True, exist_ok=True)
    out_zip = DIST_DIR / f"kbx-bridge-{version}.zip"

    files = sorted(p for p in MODULE_DIR.rglob("*") if p.is_file())
    with zipfile.ZipFile(out_zip, "w", compression=zipfile.ZIP_DEFLATED) as zf:
        for path in files:
            rel = path.relative_to(MODULE_DIR).as_posix()
            raw = path.read_bytes().replace(b"\r\n", b"\n")
            zi = zipfile.ZipInfo(rel)
            zi.create_system = 3  # Unix
            mode = 0o755 if rel.endswith(".sh") else 0o644
            zi.external_attr = (mode | 0o100000) << 16
            zf.writestr(zi, raw, compress_type=zipfile.ZIP_DEFLATED)

    print(f"Built {out_zip}")
    with zipfile.ZipFile(out_zip, "r") as zf:
        for info in zf.infolist():
            mode = (info.external_attr >> 16) & 0o777
            print(f"  {oct(mode)}  {info.filename} ({info.file_size} bytes)")


if __name__ == "__main__":
    main()
