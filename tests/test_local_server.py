#!/usr/bin/env python3
"""Unit tests for scripts/local-test-server.py."""

from __future__ import annotations

import hashlib
import importlib.util
import json
import tempfile
import threading
import unittest
import urllib.error
import urllib.request
from http.server import ThreadingHTTPServer
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SERVER_PATH = ROOT / "scripts" / "local-test-server.py"

spec = importlib.util.spec_from_file_location("local_test_server", SERVER_PATH)
assert spec is not None and spec.loader is not None
local_test_server = importlib.util.module_from_spec(spec)
spec.loader.exec_module(local_test_server)


class LocalTestServerTests(unittest.TestCase):
    def setUp(self) -> None:
        self.push_token = "test-push-token"
        self.pull_token = "test-pull-token"
        self.tmpdir = tempfile.TemporaryDirectory()
        handler = local_test_server.make_handler(
            Path(self.tmpdir.name), self.push_token, self.pull_token
        )
        self.server = ThreadingHTTPServer(("127.0.0.1", 0), handler)
        self.port = self.server.server_address[1]
        self.base_url = f"http://127.0.0.1:{self.port}"
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()

    def tearDown(self) -> None:
        self.server.shutdown()
        self.server.server_close()
        self.thread.join(timeout=5)
        self.tmpdir.cleanup()

    def _request(
        self,
        path: str,
        method: str = "GET",
        data: bytes | None = None,
        headers: dict[str, str] | None = None,
    ) -> tuple[int, dict[str, str], bytes]:
        req = urllib.request.Request(
            f"{self.base_url}{path}",
            data=data,
            method=method,
            headers=headers or {},
        )
        try:
            with urllib.request.urlopen(req, timeout=5) as resp:
                return resp.status, dict(resp.headers.items()), resp.read()
        except urllib.error.HTTPError as err:
            return err.code, dict(err.headers.items()), err.read()

    def test_missing_token_returns_401(self) -> None:
        status, _, _ = self._request("/keybox.xml.age", method="GET")
        self.assertEqual(status, 401)

    def test_invalid_key_returns_400(self) -> None:
        status, _, _ = self._request(
            "/bad/path.age",
            method="GET",
            headers={"Authorization": f"Bearer {self.pull_token}"},
        )
        self.assertEqual(status, 400)

    def test_missing_object_returns_404(self) -> None:
        status, _, _ = self._request(
            "/missing.age",
            method="GET",
            headers={"Authorization": f"Bearer {self.pull_token}"},
        )
        self.assertEqual(status, 404)

    def test_put_with_pull_token_returns_403(self) -> None:
        status, _, _ = self._request(
            "/keybox.xml.age",
            method="PUT",
            data=b"ciphertext",
            headers={"Authorization": f"Bearer {self.pull_token}"},
        )
        self.assertEqual(status, 403)

    def test_put_with_sha_mismatch_returns_400(self) -> None:
        status, _, _ = self._request(
            "/keybox.xml.age",
            method="PUT",
            data=b"ciphertext",
            headers={
                "Authorization": f"Bearer {self.push_token}",
                "X-Content-SHA256": "0" * 64,
            },
        )
        self.assertEqual(status, 400)

    def test_put_head_get_round_trip(self) -> None:
        payload = b"encrypted-age-payload-123"
        expected_sha = hashlib.sha256(payload).hexdigest()

        put_status, put_headers, put_body = self._request(
            "/keybox.xml.age",
            method="PUT",
            data=payload,
            headers={
                "Authorization": f"Bearer {self.push_token}",
                "X-Content-SHA256": expected_sha,
                "Content-Type": "application/octet-stream",
            },
        )
        self.assertEqual(put_status, 200)
        self.assertEqual(put_headers.get("X-Content-SHA256"), expected_sha)
        info = json.loads(put_body.decode("utf-8"))
        self.assertTrue(info["ok"])
        self.assertEqual(info["sha256"], expected_sha)
        self.assertEqual(info["size"], len(payload))

        head_status, head_headers, head_body = self._request(
            "/keybox.xml.age",
            method="HEAD",
            headers={"Authorization": f"Bearer {self.pull_token}"},
        )
        self.assertEqual(head_status, 200)
        self.assertEqual(head_headers.get("X-Content-SHA256"), expected_sha)
        self.assertEqual(head_body, b"")

        get_status, get_headers, get_body = self._request(
            "/keybox.xml.age",
            method="GET",
            headers={"Authorization": f"Bearer {self.pull_token}"},
        )
        self.assertEqual(get_status, 200)
        self.assertEqual(get_headers.get("X-Content-SHA256"), expected_sha)
        self.assertEqual(get_body, payload)


if __name__ == "__main__":
    unittest.main()
