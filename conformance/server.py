# /// script
# requires-python = ">=3.10"
# ///
"""Conformance fixture HTTP server, recording proxy and tripwire.

Python standard library only. The driver imports it; it also runs on its own:

    uv run conformance/server.py [--port 8765] [--proxy-port 8766]

What it does:
- Serves conformance/fixtures/ over HTTP. Each fixture root is a path prefix, so
  base_url http://127.0.0.1:<port>/good/ serves conformance/fixtures/good/.
- Sends a strong ETag (the SHA-256 of the file) and answers 304 to a matching
  If-None-Match.
- Gzips the body when the request accepts gzip and the file is not already .gz
  (as a CDN edge does). The ETag stays the identity ETag.
- Sends the CORS headers of the live data host (measured 2026-10-08 on
  data.opentideconstants.org): Access-Control-Allow-Origin *, Vary Origin,
  Access-Control-Expose-Headers ETag,Content-Length,Content-Encoding; a
  preflight (OPTIONS) gets 204 with Allow-Methods GET, HEAD, Allow-Headers
  if-none-match and Max-Age 86400.
- Applies scripted rules, one list per case (set_rules). Each rule matches the
  URL path with a regular expression and can fire a limited number of times:
    {"match": RE, "action": "status", "status": 500, "headers": {...}, "times": 1}
    {"match": RE, "action": "short_body", "delta": 100}   Content-Length is delta bytes more than the body sent; then the connection closes
    {"match": RE, "action": "truncate", "bytes": N}       a consistent response with only the first N bytes (Content-Length N)
    {"match": RE, "action": "slow", "delay_s": 5}         headers at once, the body after delay_s seconds
    {"match": RE, "action": "file", "file": "good/OTC_20991231.jsonl"}       serve another fixture file
    {"match": RE, "action": "json", "file": "good/OTC_index.json", "pointer": "/releases/1"}   serve one JSON value of a fixture (RFC 6901 pointer)
      with "set": {"/datestamp": "x", ...}, the served value is changed at those pointers first
    A file rule takes "headers" too (sent with the file, for example Content-Encoding).
  Rules are tried in order; the first active match applies. "times" null = always.
  A file or json rule's fixture must be a file under fixtures/ (validate_rule checks it). A rule that cannot be
  applied when a request comes (a JSON pointer that does not resolve, a fixture that went missing) gets a
  500, a log entry with an "error", and a line in errors; the driver fails the case with a harness error.
- Records every request (method, path, query, headers, status, time) in a log.
- stop() closes the HTTP listener and every open (keep-alive) connection, and
  puts a tripwire on the same port: it accepts any connection, records it, and
  closes it at once. A request that still reaches a handler while stopped is
  also recorded as a tripwire entry and gets no response. So "the server is
  stopped" and "no socket was opened" can both be checked. resume() serves again.
  An accept() error of the tripwire goes to trip_errors; the driver fails the case with a harness error, because
  a tripwire that cannot accept records nothing.
- start_tls() adds an https listener that serves the same fixtures, with the same
  rules and the same log, under a certificate from a throw-away CA (made with the
  openssl command at start). tls_url is its base URL and tls_ca the CA file a
  client passes as ca_file. It is for the https cases (a redirect from https to
  http).
- RecordingProxy is a forward HTTP proxy (absolute-URI requests and CONNECT)
  that records every request it relays. Its aliases map a host name (one that
  does not resolve) to the address it connects to instead. A request it cannot
  relay (the upstream refuses, or fails mid-body) gets a 502 or a cut body, a log
  entry with an "error", and a line in errors; the driver fails the case with a
  harness error.
"""
from __future__ import annotations

import argparse
import gzip
import hashlib
import http.client
import http.server
import json
import re
import select
import socket
import shutil
import socketserver
import ssl
import subprocess
import sys
import tempfile
import threading
import time
import urllib.parse
from pathlib import Path

FIXTURES = Path(__file__).resolve().parent / "fixtures"
_slow_sleep = time.sleep   # the wait of a slow rule; a test replaces this hook, never the process-wide time.sleep

CORS_HEADERS = {
    "Access-Control-Allow-Origin": "*",
    "Vary": "Origin",
    "Access-Control-Expose-Headers": "ETag,Content-Length,Content-Encoding",
}
PREFLIGHT_HEADERS = {
    "Access-Control-Allow-Origin": "*",
    "Vary": "Origin",
    "Access-Control-Allow-Methods": "GET, HEAD",
    "Access-Control-Allow-Headers": "if-none-match",
    "Access-Control-Max-Age": "86400",
}
ACTIONS = {"status", "short_body", "truncate", "slow", "file", "json"}
# action -> required fields and their types; then the optional fields of any rule
_REQUIRED = {"status": {"status": int}, "file": {"file": str}, "json": {"file": str}, "truncate": {"bytes": int}}
_OPTIONAL = {"delta": int, "delay_s": (int, float), "headers": dict, "body": str, "pointer": str, "name": str, "set": dict}
# the optional fields each action reads (any other key is a typo, and would be ignored without this check)
_ACTION_OPTIONAL = {"status": {"headers", "body"}, "short_body": {"delta"}, "truncate": set(), "slow": {"delay_s"},
                    "file": {"headers"}, "json": {"pointer", "set"}}
_COMMON = {"match", "action", "times", "name"}
# the smallest value of each number field
_MINIMUM = {"status": 100, "delta": 1, "delay_s": 0, "bytes": 0}


def validate_rule(i, r):
    """Raise ValueError when rule i is not a valid rule (see the module docstring)."""
    if not isinstance(r, dict):
        raise ValueError(f"rule {i}: not an object: {r!r}")
    if r.get("action") not in ACTIONS:
        raise ValueError(f"rule {i}: unknown rule action {r.get('action')!r}")
    if not isinstance(r.get("match"), str):
        raise ValueError(f"rule {i}: match must be a regular expression string, got {r.get('match')!r}")
    try:
        re.compile(r["match"])
    except re.error as e:
        raise ValueError(f"rule {i}: match {r['match']!r} is not a regular expression: {e}") from None
    for k, t in _REQUIRED.get(r["action"], {}).items():
        if k not in r:
            raise ValueError(f"rule {i}: action {r['action']!r} needs {k!r}")
    for k, t in {**_OPTIONAL, **_REQUIRED.get(r["action"], {})}.items():
        if k in r and (isinstance(r[k], bool) or not isinstance(r[k], t)):
            raise ValueError(f"rule {i}: {k} has the wrong type: {r[k]!r}")
    allowed = _COMMON | set(_REQUIRED.get(r["action"], {})) | _ACTION_OPTIONAL[r["action"]]
    unknown = sorted(set(r) - allowed)
    if unknown:
        raise ValueError(f"rule {i}: action {r['action']!r} has no field(s) {unknown}")
    for k, low in _MINIMUM.items():
        if k in r and r[k] < low:
            raise ValueError(f"rule {i}: {k} must be at least {low}, got {r[k]!r}")
    if "status" in r and r["status"] > 599:
        raise ValueError(f"rule {i}: status must be an HTTP status (100-599), got {r['status']!r}")
    if isinstance(r.get("pointer"), str):
        pointer_parts(r["pointer"])  # ValueError for a pointer that is not RFC 6901
    for ptr in r.get("set") or {}:
        if not pointer_parts(ptr):    # each key of set is a pointer below the served value
            raise ValueError(f"rule {i}: set needs pointers below the value, got {ptr!r}")
    if r["action"] in ("file", "json") and fixture_path(r["file"]) is None:
        raise ValueError(f"rule {i}: fixture file {r['file']!r} is not a file under conformance/fixtures")
    times = r.get("times")
    if times is not None and (isinstance(times, bool) or not isinstance(times, int) or times < 1):
        raise ValueError(f"rule {i}: times must be an integer of 1 or more, or null, got {times!r}")


def fixture_path(rel):
    """The fixture file at rel (relative to conformance/fixtures), or None when it is missing, not a file, or outside."""
    target = (FIXTURES / rel.lstrip("/")).resolve()
    if FIXTURES.resolve() not in target.parents or not target.is_file():
        return None
    return target


def pointer_parts(pointer):
    """The reference tokens of an RFC 6901 JSON pointer: "" is the whole document, and every other pointer starts
    with "/" ("/" is the member named ""). ValueError for a pointer without the leading "/"."""
    if not isinstance(pointer, str):
        raise ValueError(f"a JSON pointer must be a string, got {pointer!r}")
    if pointer == "":
        return []
    if not pointer.startswith("/"):
        raise ValueError(f"JSON pointer {pointer!r} does not start with /")
    return [p.replace("~1", "/").replace("~0", "~") for p in pointer[1:].split("/")]


def array_index(token, length):
    """An RFC 6901 array index: digits with no leading zero, inside the array."""
    if not (token == "0" or (token.isdigit() and token.isascii() and not token.startswith("0"))):
        raise ValueError(f"{token!r} is not an array index")
    i = int(token)
    if i >= length:
        raise IndexError(f"index {i} is past the end of an array of {length}")
    return i


def json_pointer(doc, pointer):
    """The value at an RFC 6901 pointer (KeyError, IndexError or ValueError when it does not resolve)."""
    for part in pointer_parts(pointer):
        if isinstance(doc, list):
            doc = doc[array_index(part, len(doc))]
        elif isinstance(doc, dict):
            doc = doc[part]
        else:
            raise KeyError(f"{part!r}: not an object or array")
    return doc


def etag_of(data: bytes) -> str:
    return '"' + hashlib.sha256(data).hexdigest() + '"'


class RequestLog:
    def __init__(self):
        self._lock = threading.Lock()
        self._entries = []

    def add(self, **entry):
        entry.setdefault("t", time.monotonic())
        with self._lock:
            self._entries.append(entry)

    def entries(self):
        with self._lock:
            return list(self._entries)

    def clear(self):
        with self._lock:
            self._entries.clear()


class _ThreadingServer(socketserver.ThreadingMixIn, http.server.HTTPServer):
    daemon_threads = True
    allow_reuse_address = True
    request_queue_size = 64


class _FixtureHandler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    server_version = "otc-fixture-server/0.1"

    def log_message(self, fmt, *args):  # quiet
        pass

    @property
    def fx(self) -> "FixtureServer":
        return self.server.fixture  # type: ignore[attr-defined]

    def setup(self):
        super().setup()
        self.fx._track(self.connection, True)

    def finish(self):
        try:
            super().finish()
        finally:
            self.fx._track(self.connection, False)

    def _stopped(self):
        """While stopped, a request on a still-open connection is a tripwire hit: record it, answer nothing."""
        if self.fx.running:
            return False
        self.fx.log.add(source="tripwire", method=None, path=None, query="", headers={}, status=None, rule=None, error=None)
        self.close_connection = True
        return True

    def _record(self, status, rule=None, error=None):
        parsed = urllib.parse.urlsplit(self.path)
        self.fx.log.add(source="server", method=self.command, path=urllib.parse.unquote(parsed.path),
                        query=parsed.query, headers={k.lower(): v for k, v in self.headers.items()},
                        status=status, rule=rule, error=error)

    def _send(self, status, body=b"", headers=None, head=False):
        self.send_response(status)
        for k, v in CORS_HEADERS.items():
            self.send_header(k, v)
        for k, v in (headers or {}).items():
            self.send_header(k, v)
        if "content-length" not in {k.lower() for k in (headers or {})}:
            self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self._started = True
        if not head and body:
            self.wfile.write(body)

    def do_OPTIONS(self):
        if self._stopped():
            return
        self._record(204)
        self.send_response(204)
        for k, v in PREFLIGHT_HEADERS.items():
            self.send_header(k, v)
        self.send_header("Content-Length", "0")
        self.end_headers()

    def do_HEAD(self):
        self.do_GET(head=True)

    def do_GET(self, head=False):
        if self._stopped():
            return
        path = urllib.parse.unquote(urllib.parse.urlsplit(self.path).path)
        rule = self.fx.take_rule(path)
        self._started = False
        try:
            self._serve(path, rule, head)
        except (BrokenPipeError, ConnectionResetError):
            pass
        except Exception as e:  # a rule that cannot be applied: log it and answer 500, do not drop the connection
            msg = f"{type(e).__name__}: {e}"
            if self._started:  # a response is already under way: no second status line or log entry; end it here
                print(f"fixture server: error while sending {path} with rule {rule!r}: {msg}", file=sys.stderr, flush=True)
                self.fx.errors.append(f"error while sending {path} with rule {rule!r}: {msg}")
                self.close_connection = True
                return
            print(f"fixture server: cannot serve {path} with rule {rule!r}: {msg}", file=sys.stderr, flush=True)
            self.fx.errors.append(f"cannot serve {path} with rule {rule!r}: {msg}")
            self._record(500, rule.get("name") if rule else None, error=msg)
            try:
                self.close_connection = True
                self._send(500, f"fixture server error: {msg}\n".encode(), {"Content-Type": "text/plain"}, head)
            except OSError:
                pass

    def _load(self, rel):
        target = fixture_path(rel)
        return None if target is None else target.read_bytes()

    def _load_rule_file(self, rule):
        """A file or json rule's fixture. A missing one is a rule that cannot be applied (a 500 and a harness error),
        never a plain 404 that a case expecting not_found or network would accept."""
        data = self._load(rule["file"])
        if data is None:
            raise FileNotFoundError(f"the rule's fixture file {rule['file']!r} is not a file under conformance/fixtures")
        return data

    def _serve(self, path, rule, head):
        action = rule["action"] if rule else None
        if action == "status":
            status = int(rule["status"])
            body = rule.get("body", "").encode()
            self._record(status, rule.get("name"))
            hdrs = dict(rule.get("headers") or {})
            hdrs.setdefault("Content-Type", "text/plain")
            self._send(status, body, hdrs, head)
            return
        served = path  # the name that decides the Content-Type
        if action == "file":
            data = self._load_rule_file(rule)
            served = rule["file"]
        elif action == "json":
            raw = self._load_rule_file(rule)
            value = json_pointer(json.loads(raw), rule.get("pointer", ""))
            for ptr, v in (rule.get("set") or {}).items():
                parts = pointer_parts(ptr)
                parent = json_pointer(value, "".join("/" + x.replace("~", "~0").replace("/", "~1") for x in parts[:-1]))
                if isinstance(parent, list):
                    parent[array_index(parts[-1], len(parent))] = v
                else:
                    parent[parts[-1]] = v
            data = (json.dumps(value, indent=1, sort_keys=True) + "\n").encode()
            served = "x.json"
        else:
            data = self._load(path)
        if data is None:
            self._record(404, rule.get("name") if rule else None)
            self._send(404, b"not found\n", {"Content-Type": "text/plain"}, head)
            return
        tag = etag_of(data)
        inm = self.headers.get("If-None-Match")
        if inm and tag in [t.strip() for t in inm.split(",")] and action not in ("short_body", "truncate", "slow"):
            self._record(304, rule.get("name") if rule else None)
            self.send_response(304)
            for k, v in CORS_HEADERS.items():
                self.send_header(k, v)
            self.send_header("ETag", tag)
            self.send_header("Content-Length", "0")
            self.end_headers()
            self._started = True
            return
        ctype = "application/json" if served.endswith((".json", ".jsonl")) else (
            "application/gzip" if served.endswith(".gz") else "text/plain")
        headers = {"ETag": tag, "Content-Type": ctype, **(rule.get("headers") or {} if action == "file" else {})}
        body = data
        accept = self.headers.get("Accept-Encoding", "")
        if "gzip" in accept.lower() and not served.endswith(".gz") and action not in ("short_body", "truncate"):
            body = gzip.compress(data, mtime=0)
            headers["Content-Encoding"] = "gzip"
        if action == "short_body":
            delta = int(rule.get("delta", 100))
            self._record(200, rule.get("name"))
            headers["Content-Length"] = str(len(body) + delta)
            headers["Connection"] = "close"
            self.close_connection = True
            self._send(200, body, headers, head)
            return
        if action == "truncate":
            body = body[: int(rule["bytes"])]
        self._record(200, rule.get("name") if rule else None)
        if action == "slow":
            self.send_response(200)
            for k, v in {**CORS_HEADERS, **headers, "Content-Length": str(len(body))}.items():
                self.send_header(k, v)
            self.end_headers()
            self._started = True
            self.wfile.flush()
            _slow_sleep(float(rule.get("delay_s", 5)))
            if not head:
                self.wfile.write(body)
            return
        self._send(200, body, headers, head)


_CA_EXT = "basicConstraints=critical,CA:TRUE\nkeyUsage=critical,keyCertSign,cRLSign\nsubjectKeyIdentifier=hash\n"
_LEAF_EXT = ("basicConstraints=critical,CA:FALSE\nkeyUsage=critical,digitalSignature,keyEncipherment\nextendedKeyUsage=serverAuth\n"
             "subjectAltName=IP:127.0.0.1,DNS:localhost\nsubjectKeyIdentifier=hash\nauthorityKeyIdentifier=keyid:always\n")


class _CrlHandler(http.server.BaseHTTPRequestHandler):
    """Only the public revocation list; never serve the PKI directory itself."""

    def log_message(self, fmt, *args):
        pass

    def do_GET(self):
        if self.path != "/ca.crl":
            self.send_error(404)
            return
        try:
            body = self.server.crl.read_bytes()  # type: ignore[attr-defined]
        except OSError as e:
            self.server.fixture.errors.append(f"CRL responder: {e}")  # type: ignore[attr-defined]
            self.send_error(500, "CRL unavailable")
            return
        self.send_response(200)
        self.send_header("Content-Type", "application/pkix-crl")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


def make_tls_files(d: Path, crl_url: str):
    """A throw-away CA and a server certificate for 127.0.0.1 signed by it (openssl command). Returns (ca, cert, key).
    The extensions are the ones a strict verifier (Python 3.13 VERIFY_X509_STRICT) requires."""
    def run(*args):
        subprocess.run(["openssl", *args], cwd=d, check=True, capture_output=True, timeout=60)
    distribution = f"crlDistributionPoints=URI:{crl_url}\n"
    (d / "ca.ext").write_text(_CA_EXT + distribution)
    (d / "leaf.ext").write_text(_LEAF_EXT + distribution)
    run("genrsa", "-out", "ca.key", "2048")
    run("req", "-new", "-key", "ca.key", "-subj", "/CN=otc conformance test CA", "-out", "ca.csr")
    run("x509", "-req", "-in", "ca.csr", "-signkey", "ca.key", "-days", "2", "-sha256", "-extfile", "ca.ext", "-out", "ca.pem")
    run("genrsa", "-out", "leaf.key", "2048")
    run("req", "-new", "-key", "leaf.key", "-subj", "/CN=127.0.0.1", "-out", "leaf.csr")
    run("x509", "-req", "-in", "leaf.csr", "-CA", "ca.pem", "-CAkey", "ca.key", "-set_serial", "2", "-days", "2", "-sha256",
        "-extfile", "leaf.ext", "-out", "leaf.pem")
    (d / "index.txt").write_text("")
    (d / "crlnumber").write_text("01\n")
    (d / "ca.cnf").write_text(
        "[ca]\ndefault_ca=fixture_ca\n[fixture_ca]\ncertificate=ca.pem\nprivate_key=ca.key\n"
        "database=index.txt\ncrlnumber=crlnumber\ndefault_md=sha256\ndefault_crl_days=1\n"
        "crl_extensions=crl_ext\n[crl_ext]\nauthorityKeyIdentifier=keyid:always\n")
    run("ca", "-gencrl", "-config", "ca.cnf", "-out", "ca.crl.pem", "-batch")
    run("crl", "-in", "ca.crl.pem", "-outform", "DER", "-out", "ca.crl")
    return d / "ca.pem", d / "leaf.pem", d / "leaf.key"


class FixtureServer:
    """The fixture HTTP server. Use start(), url, set_rules(), log, stop(), resume(), shutdown(); start_tls() adds
    an https listener (tls_url, tls_ca)."""

    def __init__(self, host="127.0.0.1", port=0):
        self.host = host
        self.port = port
        self.log = RequestLog()
        self._rules = []
        self._rules_lock = threading.Lock()
        self._httpd = None
        self._thread = None
        self._trip_sock = None
        self._trip_thread = None
        self._trip_stop = threading.Event()
        self._conns = set()
        self._conns_lock = threading.Lock()
        self.trip_errors = []
        self._tls_httpd = None
        self._tls_thread = None
        self._crl_httpd = None
        self._crl_thread = None
        self._tls_dir = None
        self.tls_url = None
        self.tls_ca = None
        # Harness errors: a rule that could not be applied to a request (the request got a 500). The driver fails
        # the case when this list is not empty, so a broken rule never looks like correct SDK error handling.
        self.errors = []
        self.running = False

    @property
    def url(self):
        return f"http://{self.host}:{self.port}"

    # rules
    def set_rules(self, rules):
        for i, r in enumerate(rules or []):
            validate_rule(i, r)
        rules = [dict(r) for r in (rules or [])]
        for r in rules:
            r.setdefault("times", None)
        with self._rules_lock:
            self._rules = rules

    def take_rule(self, path):
        with self._rules_lock:
            for r in self._rules:
                if r["times"] is not None and r["times"] <= 0:
                    continue
                if re.search(r["match"], path):
                    if r["times"] is not None:
                        r["times"] -= 1
                    return dict(r)
        return None

    # lifecycle
    def start(self):
        self._httpd = _ThreadingServer((self.host, self.port), _FixtureHandler)
        self._httpd.fixture = self  # type: ignore[attr-defined]
        self.port = self._httpd.server_address[1]
        self._thread = threading.Thread(target=self._httpd.serve_forever, kwargs={"poll_interval": 0.05}, daemon=True)
        self.running = True  # before the thread: a request right after start() or resume() is served, not a tripwire hit
        self._thread.start()
        return self

    def _track(self, conn, add):
        with self._conns_lock:
            (self._conns.add if add else self._conns.discard)(conn)

    def _close_conns(self):
        with self._conns_lock:
            conns = list(self._conns)
        for c in conns:
            try:
                c.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass

    def _close_listener(self):
        self.running = False  # first, so a handler that still gets a request treats it as a tripwire hit
        self._httpd.shutdown()
        self._httpd.server_close()
        self._close_conns()

    def stop(self):
        """Stop serving; a tripwire on the same port records and drops every connection.

        If the tripwire cannot bind, OSError is raised and the server is left stopped with no
        tripwire; resume() then serves again."""
        if not self.running:
            return
        self._close_listener()
        sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        try:
            sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            sock.bind((self.host, self.port))
            sock.listen(64)
        except OSError as e:
            sock.close()
            raise OSError(e.errno, f"fixture server: cannot put the tripwire on port {self.port}: {e.strerror or e}") from e
        sock.settimeout(0.05)
        stop = threading.Event()
        self._trip_sock, self._trip_stop = sock, stop

        def trip():
            backoff, last = 0.05, None
            while not stop.is_set():
                try:
                    conn, _ = sock.accept()
                except socket.timeout:
                    continue
                except OSError as e:
                    if stop.is_set():
                        break
                    self.trip_errors.append(repr(e))
                    if repr(e) != last:  # log each new error once, then back off quietly
                        print(f"fixture server: tripwire accept() on port {self.port} failed: {e}; retrying",
                              file=sys.stderr, flush=True)
                        last = repr(e)
                    stop.wait(backoff)
                    backoff = min(backoff * 2, 1.0)
                    continue
                backoff, last = 0.05, None
                self.log.add(source="tripwire", method=None, path=None, query="", headers={}, status=None, rule=None,
                             error=None)
                try:
                    conn.close()
                except OSError:
                    pass

        self._trip_thread = threading.Thread(target=trip, daemon=True)
        self._trip_thread.start()

    def _stop_tripwire(self):
        self._trip_stop.set()
        if self._trip_thread is not None:
            self._trip_thread.join()
            self._trip_thread = None
        if self._trip_sock is not None:
            self._trip_sock.close()
            self._trip_sock = None

    def resume(self):
        """Serve again on the same port. If the bind fails, OSError is raised and the server stays stopped."""
        if self.running:
            return
        self._stop_tripwire()
        self.start()

    def start_tls(self):
        """Serve the fixtures over https too. OSError or subprocess.CalledProcessError when it cannot (no openssl)."""
        if self._tls_httpd is not None:
            return self
        self._tls_dir = Path(tempfile.mkdtemp(prefix="otc-tls-"))
        try:
            self._crl_httpd = _ThreadingServer(("127.0.0.1", 0), _CrlHandler)
            self._crl_httpd.crl = self._tls_dir / "ca.crl"  # type: ignore[attr-defined]
            self._crl_httpd.fixture = self  # type: ignore[attr-defined]
            self._crl_thread = threading.Thread(target=self._crl_httpd.serve_forever,
                                                kwargs={"poll_interval": 0.05}, daemon=True)
            self._crl_thread.start()
            crl_url = f"http://127.0.0.1:{self._crl_httpd.server_address[1]}/ca.crl"
            ca, cert, key = make_tls_files(self._tls_dir, crl_url)
            ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
            ctx.load_cert_chain(cert, key)
            self._tls_httpd = _ThreadingServer((self.host, 0), _FixtureHandler)
            # no handshake in accept(): it happens on the first read, in the request's own thread
            self._tls_httpd.socket = ctx.wrap_socket(self._tls_httpd.socket, server_side=True, do_handshake_on_connect=False)
            self._tls_httpd.fixture = self  # type: ignore[attr-defined]
            self.tls_url = f"https://{self.host}:{self._tls_httpd.server_address[1]}"
            self.tls_ca = str(ca)
            self._tls_thread = threading.Thread(target=self._tls_httpd.serve_forever,
                                                kwargs={"poll_interval": 0.05}, daemon=True)
            self._tls_thread.start()
        except BaseException:
            self._close_tls()
            raise
        return self

    def _close_tls(self):
        for httpd, thread in ((self._tls_httpd, self._tls_thread), (self._crl_httpd, self._crl_thread)):
            if httpd is not None:
                if thread is not None and thread.ident is not None:
                    httpd.shutdown()
                    thread.join()
                httpd.server_close()
        self._tls_httpd = self._tls_thread = self._crl_httpd = self._crl_thread = None
        self.tls_url = self.tls_ca = None
        if self._tls_dir is not None:
            shutil.rmtree(self._tls_dir)
            self._tls_dir = None

    def shutdown(self):
        if self.running:
            self._close_listener()
        self._stop_tripwire()
        self._close_tls()


class _ProxyHandler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, fmt, *args):
        pass

    def _record(self, status, target, error=None):
        self.server.proxy.log.add(source="proxy", method=self.command, path=target, query="",  # type: ignore[attr-defined]
                                  headers={k.lower(): v for k, v in self.headers.items()}, status=status, rule=None,
                                  error=error)

    def _relay_failed(self, target, msg):
        """The proxy could not relay to the upstream: the harness is broken (the alias, the fixture server), not the
        SDK. The driver fails the case with a harness error, so a 502 never passes as the SDK's network error."""
        print(f"recording proxy: cannot relay {target}: {msg}", file=sys.stderr, flush=True)
        self.server.proxy.errors.append(f"cannot relay {target}: {msg}")  # type: ignore[attr-defined]

    def do_CONNECT(self):
        self.close_connection = True  # after a tunnel the connection carries no more HTTP
        host, sep, port = self.path.rpartition(":")
        host = host.strip("[]")
        if not sep or not host or not port.isdigit():
            self._record(400, self.path, error="CONNECT target is not host:port")
            self.send_error(400, "CONNECT target must be host:port")
            return
        host = self.server.proxy.aliases.get(host, host)  # type: ignore[attr-defined]
        try:
            upstream = socket.create_connection((host, int(port)), timeout=10)
        except OSError as e:
            self._record(502, self.path, error=f"{type(e).__name__}: {e}")
            self._relay_failed(self.path, f"{type(e).__name__}: {e}")
            self.send_error(502)
            return
        self._record(200, self.path)
        self.send_response(200, "Connection established")
        self.end_headers()
        conns = [self.connection, upstream]
        try:
            while True:
                r, _, x = select.select(conns, [], conns, 30)
                if x or not r:
                    break
                for s in r:
                    data = s.recv(65536)
                    if not data:
                        return
                    (upstream if s is self.connection else self.connection).sendall(data)
        except OSError:
            pass  # one side went away: the tunnel is over
        finally:
            upstream.close()

    def _relay(self):
        target = self.path
        parts = urllib.parse.urlsplit(target)
        if parts.scheme != "http" or not parts.hostname:
            self._record(400, target)
            self.send_error(400, "absolute http URI required")
            return
        try:
            length = int(self.headers.get("Content-Length") or 0)
        except ValueError:
            self._record(400, target, error="bad Content-Length")
            self.send_error(400, "bad Content-Length")
            return
        body = self.rfile.read(length) if length else None
        headers = {k: v for k, v in self.headers.items() if k.lower() not in ("proxy-connection", "connection", "keep-alive")}
        try:
            port = parts.port or 80
        except ValueError as e:
            self._record(400, target, error=f"bad port: {e}")
            self.send_error(400, "bad port")
            return
        conn = None
        try:
            try:
                host = self.server.proxy.aliases.get(parts.hostname, parts.hostname)  # type: ignore[attr-defined]
                conn = http.client.HTTPConnection(host, port, timeout=120)
                conn.request(self.command, urllib.parse.urlunsplit(("", "", parts.path or "/", parts.query, "")), body, headers)
                resp = conn.getresponse()
            except (OSError, ValueError, http.client.HTTPException) as e:
                self._record(502, target, error=f"{type(e).__name__}: {e}")
                self._relay_failed(target, f"{type(e).__name__}: {e}")
                try:
                    self.send_error(502)
                except OSError:
                    pass
                return
            self._record(resp.status, target)
            self._stream(resp, target)
        finally:
            if conn is not None:
                conn.close()

    def _stream(self, resp, target):
        """Relay the upstream response as it comes: its status, its headers (its own Content-Length, also for HEAD),
        then the body in chunks. A body that ends early (short_body) ends early here too: the proxy closes the
        connection after the bytes it got, so the client sees the same short body as without the proxy."""
        self.send_response(resp.status)
        length = None
        for k, v in resp.getheaders():
            if k.lower() in ("transfer-encoding", "connection", "keep-alive"):
                continue
            if k.lower() == "content-length":
                length = v
            self.send_header(k, v)
        if length is None:
            self.send_header("Connection", "close")
            self.close_connection = True
        self.end_headers()
        self.wfile.flush()
        if self.command == "HEAD" or resp.status in (204, 304):
            return
        while True:
            try:
                chunk = resp.read1(65536) if hasattr(resp, "read1") else resp.read(65536)
            except (OSError, http.client.HTTPException) as e:   # the upstream failed mid-body: a harness error
                self._relay_failed(target, f"reading the body: {type(e).__name__}: {e}")
                self.close_connection = True
                return
            if not chunk:
                break
            try:
                self.wfile.write(chunk)
                self.wfile.flush()
            except OSError:   # the client went away (an SDK may stop reading): its own business, not a harness error
                self.close_connection = True
                return
        if resp.length:  # upstream closed before Content-Length bytes: end the client connection the same way
            self.close_connection = True

    do_GET = _relay
    do_HEAD = _relay
    do_OPTIONS = _relay


class RecordingProxy:
    def __init__(self, host="127.0.0.1", port=0):
        self.host = host
        self.port = port
        self.log = RequestLog()
        self.aliases = {}  # host name -> the address the proxy connects to instead
        # Harness errors: a request the proxy could not relay (the driver fails the case when this is not empty)
        self.errors = []
        self._httpd = None

    @property
    def url(self):
        return f"http://{self.host}:{self.port}"

    def start(self):
        self._httpd = _ThreadingServer((self.host, self.port), _ProxyHandler)
        self._httpd.proxy = self  # type: ignore[attr-defined]
        self.port = self._httpd.server_address[1]
        threading.Thread(target=self._httpd.serve_forever, kwargs={"poll_interval": 0.05}, daemon=True).start()
        return self

    def shutdown(self):
        if self._httpd:
            self._httpd.shutdown()
            self._httpd.server_close()


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--host", default="127.0.0.1")
    ap.add_argument("--port", type=int, default=8765)
    ap.add_argument("--proxy-port", type=int, default=8766)
    ap.add_argument("--rules", help="a JSON file with a rule list")
    a = ap.parse_args()
    srv = FixtureServer(a.host, a.port).start()
    if a.rules:
        srv.set_rules(json.loads(Path(a.rules).read_text()))
    proxy = RecordingProxy(a.host, a.proxy_port).start()
    print(f"fixture server {srv.url}/  (roots: {', '.join(sorted(p.name for p in FIXTURES.iterdir() if p.is_dir()))})")
    print(f"recording proxy {proxy.url}")
    try:
        while True:
            time.sleep(3600)
    except KeyboardInterrupt:
        pass
    finally:
        srv.shutdown()
        proxy.shutdown()


if __name__ == "__main__":
    main()
