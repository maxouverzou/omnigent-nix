import http.server
import importlib.util
import json
import os
import tempfile
import threading
import time
import unittest
from pathlib import Path
from unittest.mock import patch

spec = importlib.util.spec_from_file_location("host_auth", Path(__file__).with_name("host-auth.py"))
auth = importlib.util.module_from_spec(spec)
spec.loader.exec_module(auth)


class Harness:
    def __init__(self, data, responses=None):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.data = data
        self.path = self.root / "auth_tokens.json"
        if data is not None:
            self.path.write_text(json.dumps(data))
        self.password = self.root / "password"
        self.password.write_bytes(b" p\r\n")
        self.responses = responses or {}
        self.calls = []

    def request(self, url, **kwargs):
        self.calls.append((url, kwargs))
        suffix = url.split("//", 1)[-1].split("/", 1)[-1]
        path = "/" + suffix.split("?", 1)[0]
        if path.endswith("/.well-known/omnigent.json") or path == "/.well-known/omnigent.json":
            return self.responses.get("manifest", {"auth": {"mode": "accounts"}})
        if path.endswith("/v1/me"):
            token = kwargs.get("token")
            return self.responses.get("me", {}).get(token, {"user_id": "Admin", "is_admin": True})
        if path.endswith("/oauth/token"):
            return self.responses.get("refresh", {"access_token": "new", "refresh_token": "renew", "expires_in": 3600})
        if path.endswith("/auth/login"):
            return self.responses.get("login", {"user": {"id": "admin", "is_admin": True}, "token": "fresh", "refresh_token": "rr", "expires_in": 3600})
        raise AssertionError((url, kwargs))

    def run(self, sleep=None):
        environ = {"OMNIGENT_DATA_DIR": str(self.root)}
        argv = ["helper", "http://localhost:8888/nested", "admin", str(self.password)]
        with patch.dict(os.environ, environ), patch.object(auth, "request", side_effect=self.request), \
             patch.object(auth.sys, "argv", argv), patch.object(auth.time, "sleep", sleep or (lambda _: None)):
            auth.main()
        return json.loads(self.path.read_text())

    def close(self):
        self.tmp.cleanup()


class AuthTests(unittest.TestCase):
    def test_url_validation_and_subpaths(self):
        self.assertTrue(auth.valid_base("https://example.test:8080/path"))
        for url in ("https://u:p@example.test", "https://example.test?q=x", "ftp://example.test", "https://example.test#x", "http://host:bad", "http://host:0"):
            self.assertFalse(auth.valid_base(url), url)
        self.assertEqual(auth.endpoint("http://host/base/", "/v1/me"), "http://host/base/v1/me")

    def test_cache_reuse_requires_metadata_and_identity(self):
        for meta in ({"token": "cached", "expires_at": time.time() + 300},):
            h = Harness({"http://localhost:8888/nested": meta, "other": {"org_id": 3}})
            try:
                saved = h.run()
                self.assertEqual([c[0].split("/")[-2:] for c in h.calls], [[".well-known", "omnigent.json"], ["v1", "me"]])
                self.assertEqual(saved["http://localhost:8888/nested"]["user_id"], "Admin")
                self.assertEqual(saved["other"], {"org_id": 3})
            finally: h.close()

    def test_missing_malformed_or_near_expiry_metadata_refresh_then_persists_identity(self):
        for exp in (None, "tomorrow", time.time() + 20, time.time() - 1):
            entry = {"token": "old", "refresh_token": "rt"}
            if exp is not None: entry["expires_at"] = exp
            h = Harness({"http://localhost:8888/nested": entry, "another": {"org_id": "x"}})
            try:
                all_saved = h.run()
                saved = all_saved["http://localhost:8888/nested"]
                self.assertTrue(any(x[0].endswith("/oauth/token") for x in h.calls))
                self.assertEqual(saved["token"], "new")
                self.assertEqual(saved["user_id"], "Admin")
                self.assertEqual(saved["expires_at"] > time.time() + 3500, True)
                self.assertEqual(all_saved["another"], {"org_id": "x"})
            finally: h.close()

    def test_wrong_cached_and_refresh_identity_falls_back_to_password(self):
        h = Harness({"http://localhost:8888/nested": {"token": "old", "expires_at": time.time()+300, "refresh_token": "rt"}},
                    {"me": {"old": {"user_id": "someone", "is_admin": True}, "new": {"user_id": "admin", "is_admin": False}}})
        try:
            saved = h.run()["http://localhost:8888/nested"]
            self.assertEqual(saved["token"], "fresh")
            self.assertEqual([u[0].split("/")[-1] for u in h.calls].count("login"), 1)
        finally: h.close()

    def test_wrong_password_login_identity_and_nonadmin_never_persist(self):
        for user in ({"id": "someone", "is_admin": True}, {"id": "admin", "is_admin": False}):
            h = Harness({}, {"login": {"user": user, "token": "fresh", "expires_in": 3600}})
            try:
                with self.assertRaisesRegex(RuntimeError, "bounded retries"):
                    h.run()
                self.assertNotIn("http://localhost:8888/nested", json.loads(h.path.read_text()))
            finally: h.close()

    def test_bad_refresh_falls_back_and_expiry_is_strict(self):
        for response in ({"access_token": "x", "expires_in": 0}, {"access_token": "x", "expires_in": float("inf")}, [], {"access_token": "x", "expires_in": 300, "refresh_token": ""}):
            h = Harness({"http://localhost:8888/nested": {"refresh_token": "rt"}}, {"refresh": response})
            try: self.assertEqual(h.run()["http://localhost:8888/nested"]["token"], "fresh")
            finally: h.close()

    def test_password_failure_has_bounded_retries_and_preserves_password_bytes(self):
        h = Harness({"unrelated": {"org_id": 8}}, {"login": {"bad": True}})
        sleeps = []
        try:
            with self.assertRaises(RuntimeError): h.run(sleeps.append)
            login_calls = [c for c in h.calls if c[0].endswith("/auth/login")]
            self.assertEqual(len(login_calls), 3)
            self.assertEqual(sleeps, [1, 2])
            self.assertEqual(login_calls[0][1]["payload"]["password"], " p\r")
        finally: h.close()

    def test_empty_password_and_mode_mismatch_send_no_credentials(self):
        h = Harness(None, {"manifest": {"auth": {"mode": "header"}}})
        try:
            with self.assertRaisesRegex(RuntimeError, "mode"):
                h.run()
            self.assertEqual(len(h.calls), 1)
        finally: h.close()
        h = Harness(None)
        h.password.write_bytes(b"\n")
        try:
            with self.assertRaisesRegex(ValueError, "empty"):
                h.run()
            self.assertEqual(h.calls, [])
        finally: h.close()

    def test_corrupt_store_is_replaced_and_permissions_are_private(self):
        h = Harness(None)
        h.path.write_text("{")
        try:
            saved = h.run()
            self.assertEqual(saved["http://localhost:8888/nested"]["user_id"], "Admin")
            self.assertEqual(h.path.stat().st_mode & 0o777, 0o600)
            self.assertEqual(h.root.stat().st_mode & 0o777, 0o700)
        finally: h.close()

    def test_lock_uses_cli_filename_and_lock_deadline(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "auth_tokens.json"
            with auth.token_lock(path):
                self.assertTrue((Path(directory) / "auth_tokens.lock").exists())
                with self.assertRaises(TimeoutError):
                    with auth.token_lock(path, timeout=0):
                        self.fail("a competing lock must not be acquired")

    def test_all_trailing_lfs_are_stripped_without_normalizing_cr(self):
        h = Harness(None)
        h.password.write_bytes(b" spaced password\r\n\n")
        try:
            h.run()
            login = next(kwargs for url, kwargs in h.calls if url.endswith("/auth/login"))
            self.assertEqual(login["payload"]["password"], " spaced password\r")
        finally:
            h.close()

    def test_actual_http_redirect_does_not_forward_credentials(self):
        received = []
        class Handler(http.server.BaseHTTPRequestHandler):
            def do_POST(self):
                received.append((self.path, self.headers.get("Authorization"), self.rfile.read(int(self.headers.get("Content-Length", 0)))))
                self.send_response(302); self.send_header("Location", f"http://127.0.0.1:{self.server.server_port}/sink"); self.end_headers()
            def do_GET(self):
                received.append((self.path, self.headers.get("Authorization"), b""))
                self.send_response(302); self.send_header("Location", f"http://127.0.0.1:{self.server.server_port}/sink"); self.end_headers()
            def log_message(self, *args): pass
        server = http.server.HTTPServer(("127.0.0.1", 0), Handler)
        thread = threading.Thread(target=server.serve_forever, daemon=True); thread.start()
        try:
            base = f"http://127.0.0.1:{server.server_port}"
            for url, kwargs in (
                (base + "/login", {"method": "POST", "payload": {"password": "secret"}}),
                (base + "/me", {"token": "bearer-secret"}),
            ):
                with self.assertRaises(Exception) as caught:
                    auth.request(url, **kwargs)
                if hasattr(caught.exception, "close"):
                    caught.exception.close()
            self.assertEqual(len(received), 2)
            self.assertTrue(all(path != "/sink" for path, _, _ in received))
            self.assertEqual(json.loads(received[0][2]), {"password": "secret"})
        finally:
            server.shutdown(); thread.join(); server.server_close()

    def test_external_hostname_is_not_substituted_for_configured_server(self):
        h = Harness(None)
        try:
            h.run()
            self.assertTrue(all(url.startswith("http://localhost:8888/nested/") for url, _ in h.calls))
        finally: h.close()


if __name__ == "__main__":
    unittest.main()
