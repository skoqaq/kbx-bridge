#!/usr/bin/env python3
"""Local HTTP test server mirroring worker/src/index.js contract."""

from __future__ import annotations

import argparse
import hashlib
import hmac
import json
import os
import re
from datetime import datetime, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import urlparse

ALLOWED_KEY = re.compile(r"^[A-Za-z0-9._-]{1,64}$")
SHA256_RE = re.compile(r"^[a-f0-9]{64}$")
MAX_BYTES = 1024 * 1024


def extract_bearer(auth_header: str | None) -> str | None:
    if not auth_header or not auth_header.startswith("Bearer "):
        return None
    token = auth_header[7:].strip()
    return token or None


def make_handler(store_dir: Path, push_token: str, pull_token: str):
    store_dir.mkdir(parents=True, exist_ok=True)

    class Handler(BaseHTTPRequestHandler):
        def _send_text(self, status: int, text: str) -> None:
            data = text.encode("utf-8")
            self.send_response(status)
            self.send_header("Content-Type", "text/plain; charset=utf-8")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            if self.command != "HEAD":
                self.wfile.write(data)

        def _parse_and_auth(self) -> tuple[str | None, str | None]:
            key = urlparse(self.path).path.lstrip("/")
            if not ALLOWED_KEY.match(key):
                self._send_text(400, "Invalid key\n")
                return None, None
            token = extract_bearer(self.headers.get("Authorization"))
            if not token:
                self._send_text(401, "Unauthorized\n")
                return None, None
            return key, token

        def do_PUT(self) -> None:
            key, token = self._parse_and_auth()
            if key is None or token is None:
                return
            if not push_token or not hmac.compare_digest(token, push_token):
                self._send_text(403, "Forbidden\n")
                return
            try:
                content_length = int(self.headers.get("Content-Length", "0"))
            except ValueError:
                self._send_text(400, "Invalid Content-Length\n")
                return
            if content_length <= 0 or content_length > MAX_BYTES:
                self._send_text(413, "Invalid payload size\n")
                return
            body = self.rfile.read(content_length)
            if len(body) == 0 or len(body) > MAX_BYTES:
                self._send_text(413, "Invalid payload size\n")
                return
            actual_sha = hashlib.sha256(body).hexdigest()
            declared_sha = (self.headers.get("X-Content-SHA256") or "").strip().lower()
            if declared_sha and (not SHA256_RE.match(declared_sha) or declared_sha != actual_sha):
                self._send_text(400, "SHA-256 mismatch\n")
                return

            payload_path = store_dir / key
            meta_path = store_dir / f"{key}.meta.json"
            tmp_payload = store_dir / f".{key}.tmp.{os.getpid()}"
            tmp_meta = store_dir / f".{key}.meta.tmp.{os.getpid()}"
            tmp_payload.write_bytes(body)
            os.replace(tmp_payload, payload_path)

            meta = {
                "key": key,
                "sha256": actual_sha,
                "size": len(body),
                "updatedAt": datetime.now(timezone.utc).isoformat().replace("+00:00", "Z"),
            }
            tmp_meta.write_text(json.dumps(meta, indent=2), encoding="utf-8")
            os.replace(tmp_meta, meta_path)

            resp = json.dumps(
                {"ok": True, "key": key, "sha256": actual_sha, "size": len(body)}
            ).encode("utf-8")
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("X-Content-SHA256", actual_sha)
            self.send_header("Content-Length", str(len(resp)))
            self.end_headers()
            self.wfile.write(resp)

        def _handle_read(self, head_only: bool) -> None:
            key, token = self._parse_and_auth()
            if key is None or token is None:
                return
            can_pull = bool(pull_token) and hmac.compare_digest(token, pull_token)
            can_push = bool(push_token) and hmac.compare_digest(token, push_token)
            if not (can_pull or can_push):
                self._send_text(403, "Forbidden\n")
                return

            payload_path = store_dir / key
            meta_path = store_dir / f"{key}.meta.json"
            if not payload_path.is_file():
                self._send_text(404, "Not found\n")
                return

            sha = ""
            if meta_path.is_file():
                try:
                    sha = str(json.loads(meta_path.read_text(encoding="utf-8")).get("sha256", ""))
                except Exception:
                    sha = ""
            size = payload_path.stat().st_size

            self.send_response(200)
            self.send_header("Content-Type", "application/octet-stream")
            self.send_header("Cache-Control", "no-store")
            self.send_header("X-Content-SHA256", sha)
            self.send_header("Content-Length", str(size))
            self.end_headers()
            if not head_only:
                self.wfile.write(payload_path.read_bytes())

        def do_GET(self) -> None:
            self._handle_read(head_only=False)

        def do_HEAD(self) -> None:
            self._handle_read(head_only=True)

        def log_message(self, fmt: str, *args) -> None:
            ts = datetime.now().strftime("%Y-%m-%d %H:%M:%S")
            print(f"[local-test-server] {ts} {self.address_string()} {fmt % args}", flush=True)

    return Handler


def main() -> None:
    parser = argparse.ArgumentParser(description="Local Worker+R2 test gateway")
    parser.add_argument("--host", default="127.0.0.1")
    parser.add_argument("--port", type=int, default=18787)
    parser.add_argument("--store-dir", default=".local-test-store")
    args = parser.parse_args()

    push_token = os.environ.get("PUSH_TOKEN", "")
    pull_token = os.environ.get("PULL_TOKEN", "")
    if not push_token or not pull_token:
        raise SystemExit("ERROR: PUSH_TOKEN and PULL_TOKEN env vars are required")

    handler = make_handler(Path(args.store_dir), push_token, pull_token)
    server = ThreadingHTTPServer((args.host, args.port), handler)
    print(
        f"[local-test-server] Listening on http://{args.host}:{args.port} (store={args.store_dir})",
        flush=True,
    )
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()


if __name__ == "__main__":
    main()
