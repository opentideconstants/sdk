"""Actual C runner controls for Windows proxy CA replacement."""
from __future__ import annotations

import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "conformance"))
import server  # noqa: E402

ROOT_ERROR = (
    r"(?i)(SEC_E_UNTRUSTED_ROOT|untrusted root|self[- ]signed|"
    r"unable to get local issuer|issuer certificate|certificate chain.*authority)"
)
HOST_ERROR = (
    r"(?i)(hostname|host name|IP address mismatch|certificate.*(name|match)|"
    r"SEC_E_WRONG_PRINCIPAL|CERT_E_CN_NO_MATCH)"
)


class CProxyCaTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        value = os.environ.get("OTC_C_PROXY_RUNNER")
        if not value:
            raise RuntimeError("OTC_C_PROXY_RUNNER must name the actual built C fetch runner")
        binary = Path(value).expanduser()
        cls.runner = (binary if binary.is_absolute() else ROOT / binary).resolve()
        if not cls.runner.is_file():
            raise RuntimeError(f"Actual C runner does not exist: {cls.runner}")

    def fixture(self, *, wrong_host=False):
        fixture = server.FixtureServer()
        self.addCleanup(fixture.shutdown)
        fixture.start()
        if wrong_host:
            original = "subjectAltName=IP:127.0.0.1,DNS:localhost"
            self.assertIn(original, server._LEAF_EXT)
            extension = server._LEAF_EXT.replace(original, "subjectAltName=DNS:wrong.invalid")
            # Change only certificate-generation input. TLS and SDK replies stay real.
            with patch.object(server, "_LEAF_EXT", extension):
                fixture.start_tls()
        else:
            fixture.start_tls()
        return fixture

    def open_proxy(self, fixture, *, ca_file=None, env_file=None, label):
        blocked = {
            "http_proxy", "https_proxy", "all_proxy", "no_proxy",
            "ssl_cert_file", "curl_ca_bundle", "curl_ssl_backend",
        }
        environment = {
            key: value for key, value in os.environ.items()
            if key.lower() not in blocked and not key.upper().startswith("OPENTIDECONSTANTS_")
        }
        if env_file is not None:
            environment["SSL_CERT_FILE"] = str(env_file)
        with tempfile.TemporaryDirectory(prefix="otc-proxy-ca-") as temporary:
            isolated = Path(temporary)
            for key in ("HOME", "USERPROFILE", "XDG_CACHE_HOME", "LOCALAPPDATA"):
                environment[key] = str(isolated)
            arguments = {
                "base_url": "http://otc-target.invalid/good/",
                "cache_dir": str(isolated / "cache"),
                "proxy": fixture.tls_url,
                "on_network_error": "raise",
            }
            if ca_file is not None:
                arguments["ca_file"] = str(ca_file)
            request = {"case": label, "step": 0, "op": "open", "args": arguments}
            completed = subprocess.run(
                [str(self.runner)], input=json.dumps(request) + "\n",
                capture_output=True, text=True, timeout=60, cwd=ROOT, env=environment,
            )
        self.assertEqual(completed.returncode, 0, completed.stdout + completed.stderr)
        lines = completed.stdout.splitlines()
        self.assertEqual(len(lines), 2, completed.stdout + completed.stderr)
        greeting, reply = (json.loads(line) for line in lines)
        self.assertIsInstance(greeting, dict)
        self.assertIn("hello", greeting)
        hello = greeting["hello"]
        self.assertIsInstance(hello, dict)
        self.assertIn(hello.get("runner"), ("c", "c-fetch"))
        self.assertIn("fetch", hello.get("features", []))
        self.assertIsInstance(reply, dict)
        self.assertIn("ok", reply)
        self.assertEqual(fixture.errors, [], str(fixture.errors))
        print(f"{label}: {json.dumps(reply, sort_keys=True)}")
        return reply

    def assert_loaded(self, fixture, reply):
        self.assertTrue(reply["ok"], str(reply))
        self.assertEqual(reply["result"]["datestamp"], "20991231.2")
        self.assertEqual(reply["result"]["loaded_from"], "download")
        latest = [entry for entry in fixture.log.entries()
                  if re.match(r"^/good/OTC_latest", entry["path"])]
        self.assertEqual(len(latest), 1, str(fixture.log.entries()))

    def assert_rejected(self, fixture, reply, *, code="network", reason=ROOT_ERROR):
        self.assertFalse(reply["ok"], str(reply))
        self.assertEqual(reply["error"]["code"], code)
        self.assertRegex(reply["error"].get("message", ""), reason)
        self.assertEqual(fixture.log.entries(), [], str(fixture.log.entries()))

    def test_ca_file(self):
        fixture = self.fixture()
        reply = self.open_proxy(fixture, ca_file=fixture.tls_ca, label="explicit-file")
        self.assert_loaded(fixture, reply)

    def test_ssl_cert_file(self):
        fixture = self.fixture()
        reply = self.open_proxy(fixture, env_file=fixture.tls_ca, label="environment-file")
        self.assert_loaded(fixture, reply)

    def test_ca_file_overrides_env(self):
        fixture, unrelated = self.fixture(), self.fixture()
        reply = self.open_proxy(fixture, ca_file=fixture.tls_ca, env_file=unrelated.tls_ca,
                                label="option-over-environment")
        self.assert_loaded(fixture, reply)

    def test_bad_option_does_not_fall_back_to_env(self):
        fixture, unrelated = self.fixture(), self.fixture()
        reply = self.open_proxy(fixture, ca_file=unrelated.tls_ca, env_file=fixture.tls_ca,
                                label="bad-option-no-environment-fallback")
        reason = ROOT_ERROR + (r"|schannel: the revocation status is unknown$" if sys.platform == "win32" else "")
        self.assert_rejected(fixture, reply, reason=reason)

    def test_no_file_uses_default_trust(self):
        fixture = self.fixture()
        reply = self.open_proxy(fixture, label="no-file-default-trust")
        self.assert_rejected(fixture, reply)

    def test_unknown_root(self):
        fixture, unrelated = self.fixture(), self.fixture()
        reply = self.open_proxy(fixture, ca_file=unrelated.tls_ca, label="unknown-root")
        reason = ROOT_ERROR + (r"|schannel: the revocation status is unknown$" if sys.platform == "win32" else "")
        self.assert_rejected(fixture, reply, reason=reason)

    def test_wrong_host(self):
        fixture = self.fixture(wrong_host=True)
        reply = self.open_proxy(fixture, ca_file=fixture.tls_ca, label="wrong-host")
        reason = HOST_ERROR + (r"|: SSL peer certificate or SSH remote key was not OK$" if sys.platform == "win32" else "")
        self.assert_rejected(fixture, reply, reason=reason)

    def test_revoked_leaf(self):
        fixture = self.fixture()
        directory = fixture._tls_dir
        commands = (
            ("ca", "-config", "ca.cnf", "-revoke", "leaf.pem", "-batch"),
            ("ca", "-gencrl", "-config", "ca.cnf", "-out", "ca.crl.pem", "-batch"),
            ("crl", "-in", "ca.crl.pem", "-outform", "DER", "-out", "ca.crl"),
        )
        for command in commands:
            result = subprocess.run(["openssl", *command], cwd=directory,
                                    capture_output=True, text=True, timeout=30)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        reply = self.open_proxy(fixture, ca_file=fixture.tls_ca, label="revoked-leaf")
        self.assert_rejected(fixture, reply, reason=r"(?i)revoked")

    def test_missing_file_is_io(self):
        fixture = self.fixture()
        missing = fixture._tls_dir / "missing-ca.pem"
        self.assertFalse(missing.exists())
        reply = self.open_proxy(fixture, ca_file=missing, env_file=fixture.tls_ca,
                                label="missing-file-no-fallback")
        self.assert_rejected(fixture, reply, code="io", reason=r"(?i)cannot read.*ca_file")


if __name__ == "__main__":
    unittest.main()
