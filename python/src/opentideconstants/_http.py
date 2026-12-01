"""HTTP: proxies, CA file, connect and read timeouts, retries, gzip, User-Agent.
Standard library only (http.client), so the proxy rules are the same on every platform."""
from __future__ import annotations

import base64
import gzip
import hashlib
import http.client
import logging
import os
import re
import socket
import ssl
import time
import zlib
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass
from typing import Optional
from urllib.parse import unquote, urljoin, urlsplit
from urllib.request import proxy_bypass_environment

from ._errors import FileError, InvalidArgumentError, NetworkError, redact_credentials, redact_url

CONNECT_TIMEOUT_S = 10.0
READ_TIMEOUT_S = 60.0
TIMEOUT_MIN_S = 0.001  # the range of the timeout option, in every SDK
TIMEOUT_MAX_S = 1e6
ATTEMPTS = 3
BACKOFF_S = (1.0, 2.0)  # the waits between the 3 attempts
RETRY_AFTER_MAX_S = 60.0
CHUNK = 1 << 16
MAX_REDIRECTS = 5
# Several compressed spans in one request: at most this many ranges and bytes per request, and at most this many
# single-range requests at once when the server does not answer a multi-range request with multipart/byteranges.
MULTI_RANGE_MAX = 64
MULTI_RANGE_MAX_BYTES = 4 << 20
RANGE_CONCURRENCY = 8
_REDIRECTS = (301, 302, 303, 307, 308)


@dataclass
class Response:
    status: int
    headers: dict
    body: bytes = b""
    sha256: Optional[str] = None
    size: int = 0


class _SinkError(Exception):
    """A local write to the sink failed: local IO, not a network error, and never retried."""

    def __init__(self, error: OSError):
        super().__init__(str(error))
        self.error = error


def check_http_url(name: str, url) -> None:
    """An absolute http or https URL with a host and a valid port, else InvalidArgumentError."""
    try:
        u = urlsplit(url) if isinstance(url, str) else None
        ok = u is not None and u.scheme in ("http", "https") and bool(u.hostname)
        if ok:
            u.port  # noqa: B018 - raises ValueError for a bad port
    except ValueError:
        ok = False
    if not ok:
        shown = redact_url(url) if isinstance(url, str) else url  # no user or password in the message
        raise InvalidArgumentError(f"{name} must be an absolute http or https URL, not {shown!r}")


class _Multi:
    """The spans of one multi-range request: sorted, disjoint (start, length) pairs of a file of total bytes."""

    def __init__(self, spans, total):
        self.spans, self.total = spans, total
        self.header = "bytes=" + ",".join(f"{s}-{s + n - 1}" for s, n in spans)
        # the parts, their headers and delimiters: a body that is larger is not the answer to this request
        self.limit = sum(n for _, n in spans) + 256 * len(spans) + 1024


def _content_range(value, total):
    """(start, length) of a Content-Range "bytes a-b/total", or None."""
    m = re.fullmatch(r"\s*bytes\s+([0-9]+)-([0-9]+)/([0-9]+)\s*", value or "")
    if m is None or int(m.group(3)) != total or int(m.group(2)) < int(m.group(1)) or int(m.group(2)) >= total:
        return None
    return int(m.group(1)), int(m.group(2)) - int(m.group(1)) + 1


def multipart_byteranges(body, content_type, total):
    """The (start, bytes) parts of a multipart/byteranges body; ValueError when it is not one."""
    m = re.search(r"boundary=(?:\"([^\"]+)\"|([^;\s]+))", content_type or "", re.IGNORECASE)
    if m is None:
        raise ValueError("no multipart boundary")
    delimiter = b"--" + (m.group(1) or m.group(2)).encode("latin-1")
    position = body.find(delimiter)
    if position < 0:
        raise ValueError("no multipart delimiter")
    parts = []
    while True:
        position += len(delimiter)
        if body[position:position + 2] == b"--":
            return parts
        start = body.find(b"\r\n", position)
        end = body.find(b"\r\n\r\n", start) if start >= 0 else -1
        if start < 0 or end < 0:
            raise ValueError("truncated multipart headers")
        headers = {}
        for line in body[start + 2:end].split(b"\r\n"):
            name, _, value = line.decode("latin-1").partition(":")
            headers[name.strip().lower()] = value.strip()
        span = _content_range(headers.get("content-range"), total)
        if span is None:
            raise ValueError("a multipart part has no valid Content-Range")
        data = body[end + 4:end + 4 + span[1]]
        position = end + 4 + span[1]
        if len(data) != span[1] or body[position:position + 2] != b"\r\n" or not body.startswith(delimiter, position + 2):
            raise ValueError("a multipart part is truncated")
        parts.append((span[0], data))
        position += 2


class _Retry(Exception):
    def __init__(self, error: NetworkError, retry_after: Optional[float] = None):
        super().__init__(str(error))
        self.error = error
        self.retry_after = retry_after


def _env(*names):
    for n in names:
        v = os.environ.get(n)
        if v:
            return v
    return None


class Http:
    def __init__(self, *, user_agent: str, timeout=None, proxy=None, ca_file=None,
                 logger: Optional[logging.Logger] = None):
        self.user_agent = user_agent
        self.connect_timeout = CONNECT_TIMEOUT_S if timeout is None else float(timeout)
        self.read_timeout = READ_TIMEOUT_S if timeout is None else float(timeout)
        if proxy is not None:
            check_http_url("proxy", proxy)
        self.proxy = proxy
        self.log = logger or logging.getLogger("opentideconstants")
        self._ctx = None
        self._proxy_ctx = None
        # ca_file, else SSL_CERT_FILE: checked at construction, before any network access; io, never retried and
        # never a reason to fall back to the cache
        what = "ca_file"
        if ca_file is None and os.environ.get("SSL_CERT_FILE"):
            ca_file, what = os.environ["SSL_CERT_FILE"], "SSL_CERT_FILE"
        if ca_file is not None:
            try:
                with open(ca_file, "rb"):
                    pass
            except (OSError, TypeError) as e:
                raise FileError(f"cannot read {what} {ca_file}: {e}", path=str(ca_file),
                                cause=e if isinstance(e, OSError) else None) from e
            try:
                self._ctx = ssl.create_default_context(cafile=ca_file)
            except ssl.SSLError as e:
                raise InvalidArgumentError(f"{what} {ca_file} is not a PEM certificate file: {e}") from e
        self.ca_file = ca_file

    # ---- connection

    def _context(self):
        """The TLS context of the hop to an https target: ca_file alone when it is set, else the system roots."""
        if self._ctx is None:
            self._ctx = ssl.create_default_context(cafile=self.ca_file) if self.ca_file else ssl.create_default_context()
        return self._ctx

    def _proxy_context(self):
        """The TLS context of the hop to an https proxy: the system roots plus ca_file, so a ca_file meant for the
        target does not drop the roots a public proxy's certificate chains to, and a private-CA proxy is trusted
        too."""
        if self._proxy_ctx is None:
            ctx = ssl.create_default_context()
            if self.ca_file:
                ctx.load_verify_locations(cafile=self.ca_file)
            self._proxy_ctx = ctx
        return self._proxy_ctx

    def _proxy_for(self, u) -> Optional[str]:
        if self.proxy:
            return self.proxy
        if u.scheme == "https":
            p = _env("https_proxy", "HTTPS_PROXY")
        elif os.environ.get("REQUEST_METHOD"):
            # httpoxy: in a CGI process, HTTP_PROXY may come from a client's Proxy: header
            p = _env("http_proxy")
        else:
            p = _env("http_proxy", "HTTP_PROXY")
        if not p:
            return None
        no = _env("no_proxy", "NO_PROXY")
        if no and u.hostname and proxy_bypass_environment(u.hostname, {"no": no}):
            return None
        return p

    def _connect(self, url: str):
        u = urlsplit(url)
        try:
            if u.scheme not in ("http", "https") or not u.hostname:
                raise ValueError("not an http(s) URL")
            port = u.port or (443 if u.scheme == "https" else 80)
            proxy = self._proxy_for(u)
            p = urlsplit(proxy if "://" in proxy else "http://" + proxy) if proxy else None
            if p is not None:
                if p.scheme not in ("http", "https") or not p.hostname:
                    raise ValueError(f"bad proxy {redact_url(proxy)!r}")
                ph, pp = p.hostname, p.port or (443 if p.scheme == "https" else 80)
                if p.scheme == "https" and u.scheme == "https":
                    raise ValueError("an https proxy for an https URL is not supported; use an http proxy")
        except ValueError as e:  # a bad URL, port or proxy: retrying cannot help
            raise NetworkError(f"bad URL {url} (or its proxy): {e}", url=url) from e
        path = (u.path or "/") + (f"?{u.query}" if u.query else "")
        extra = {}
        if proxy:
            auth = _proxy_auth(p)
            if u.scheme == "https":
                # CONNECT through the proxy, then TLS to the server
                conn = http.client.HTTPSConnection(ph, pp, timeout=self.connect_timeout, context=self._context())
                conn.set_tunnel(u.hostname, port, headers=auth)
            else:
                if p.scheme == "https":
                    conn = http.client.HTTPSConnection(ph, pp, timeout=self.connect_timeout,
                                                       context=self._proxy_context())
                else:
                    conn = http.client.HTTPConnection(ph, pp, timeout=self.connect_timeout)
                path = url
                extra = auth
        elif u.scheme == "https":
            conn = http.client.HTTPSConnection(u.hostname, port, timeout=self.connect_timeout, context=self._context())
        else:
            conn = http.client.HTTPConnection(u.hostname, port, timeout=self.connect_timeout)
        conn.connect()
        conn.sock.settimeout(self.read_timeout)
        return conn, path, extra

    # ---- one attempt

    def _once(self, url, headers, sink, decode, bounds=None):
        conn = None
        try:
            conn, path, extra = self._connect(url)
            h = {"User-Agent": self.user_agent, **headers, **extra}
            conn.request("GET", path, headers=h)
            resp = conn.getresponse()
            status = resp.status
            rh = {k.lower(): v for k, v in resp.getheaders()}
            if status in (304, 404) or status in _REDIRECTS:
                resp.read()
                return Response(status, rh)
            if status == 429 or status >= 500:
                resp.read()
                ra = rh.get("retry-after")
                try:
                    ra = min(float(ra), RETRY_AFTER_MAX_S) if ra is not None else None
                except ValueError:
                    ra = None
                raise _Retry(NetworkError(f"HTTP {status} for {url}", url=url, status=status), ra)
            if isinstance(bounds, _Multi):
                # 206 multipart/byteranges, or one 206 part that covers spans; anything else is not read
                if status != 206:
                    return Response(status, rh)
                if rh.get("content-encoding", "identity").strip().lower() not in ("identity", ""):
                    raise NetworkError(f"invalid multi-range response for {url}", url=url, status=status)
                body = resp.read(bounds.limit + 1)
                if len(body) > bounds.limit:
                    # more than the spans asked for (a server that merged them with the bytes between):
                    # left unread, and the caller reads each span alone
                    return Response(status, rh, None)
                clen = rh.get("content-length")
                if clen is not None and clen.isdigit() and int(clen) != len(body):
                    raise _Retry(NetworkError(f"short multi-range body for {url}", url=url, status=status))
                return Response(status, rh, body, None, len(body))
            if bounds is not None:
                start, length, total = bounds
                expected = f"bytes {start}-{start + length - 1}/{total}"
                if status != 206 or rh.get("content-range") != expected \
                        or rh.get("content-encoding", "identity").strip().lower() not in ("identity", "") \
                        or (rh.get("content-length") is not None and rh["content-length"] != str(length)):
                    raise NetworkError(f"invalid Range response for {url}", url=url, status=status)
                body = resp.read(length + 1)
                if len(body) < length:
                    raise _Retry(NetworkError(f"short Range body for {url}", url=url, status=status))
                if len(body) > length:
                    raise NetworkError(f"oversized Range body for {url}", url=url, status=status)
                return Response(status, rh, body, hashlib.sha256(body).hexdigest(), len(body))
            if status != 200:
                resp.read()
                raise NetworkError(f"HTTP {status} for {url}", url=url, status=status)
            enc = rh.get("content-encoding", "identity").strip().lower()
            if enc not in ("identity", "gzip", ""):
                raise NetworkError(f"unsupported Content-Encoding {enc!r} from {url}", url=url, status=status)
            # decode only what this SDK asked for: a .json.gz sent with Content-Encoding: gzip stays gzip bytes
            dec = _Gunzip() if enc == "gzip" and decode else None
            sha = hashlib.sha256()
            size = 0
            parts = []
            raw_size = 0
            while True:
                chunk = resp.read(CHUNK)
                if not chunk:
                    break
                raw_size += len(chunk)
                if dec is not None:
                    chunk = dec.decompress(chunk)
                sha.update(chunk)
                size += len(chunk)
                if sink is not None:
                    _write(sink, chunk)
                else:
                    parts.append(chunk)
            clen = rh.get("content-length")
            if clen is not None and clen.isdigit() and int(clen) != raw_size:
                raise http.client.IncompleteRead(b"", int(clen) - raw_size)
            if dec is not None:
                tail = dec.finish()
                if tail is None:
                    raise _Retry(NetworkError(f"truncated gzip body from {url}", url=url, status=status))
                sha.update(tail)
                size += len(tail)
                if sink is not None:
                    _write(sink, tail)
                else:
                    parts.append(tail)
            return Response(status, rh, b"".join(parts), sha.hexdigest(), size)
        except (_Retry, NetworkError, _SinkError):
            raise
        except ssl.SSLCertVerificationError as e:  # TLS: a network error, but retrying cannot help
            raise NetworkError(f"TLS certificate check failed for {url}: {e}", url=url) from e
        except http.client.InvalidURL as e:
            raise NetworkError(f"bad URL {url}: {e}", url=url) from e
        except (http.client.IncompleteRead, http.client.HTTPException, OSError, zlib.error, EOFError) as e:
            err = NetworkError(f"{type(e).__name__} for {url}: {e}", url=url)
            err.__cause__ = e
            raise _Retry(err) from e
        finally:
            if conn is not None:
                conn.close()

    def _follow(self, url, headers, sink, decode, bounds=None):
        """One attempt, following up to 5 redirects. A 6th redirect, or a redirect from https to
        http, is a network error that is not retried."""
        for hop in range(MAX_REDIRECTS + 1):
            r = self._once(url, headers, sink, decode) if bounds is None else self._once(url, headers, sink, decode, bounds)
            if r.status not in _REDIRECTS:
                return r
            loc = r.headers.get("location")
            if not loc:
                raise NetworkError(f"HTTP {r.status} with no Location for {url}", url=url, status=r.status)
            nxt = urljoin(url, loc)
            if urlsplit(url).scheme == "https" and urlsplit(nxt).scheme != "https":
                raise NetworkError(f"refused a redirect from https to {nxt}", url=url, status=r.status)
            self.log.debug("GET %s -> %s %s", redact_credentials(url), r.status, redact_credentials(nxt))
            url = nxt
        raise NetworkError(f"more than {MAX_REDIRECTS} redirects for {url}", url=url, status=r.status)

    def range(self, url: str, start: int, length: int, total: int) -> bytes:
        """Read one bounded immutable compressed span; reject ignored Range before reading its body."""
        if start < 0 or length <= 0 or start + length > total:
            raise InvalidArgumentError("invalid compressed Range bounds")
        headers = {"Range": f"bytes={start}-{start + length - 1}", "Accept-Encoding": "identity"}
        for attempt in range(ATTEMPTS):
            try:
                response = self._follow(url, headers, None, False, (start, length, total))
                if response.status != 206:
                    raise NetworkError(f"HTTP {response.status} for Range {url}", url=url, status=response.status)
                return response.body
            except _Retry as error:
                if attempt + 1 == ATTEMPTS:
                    raise error.error from error
                time.sleep(max(BACKOFF_S[attempt], error.retry_after or 0))

    def ranges(self, url: str, spans, total: int) -> dict:
        """Read several bounded immutable compressed spans: {start: bytes} for every (start, length) asked for.
        Spans go in multi-range requests of at most MULTI_RANGE_MAX ranges and MULTI_RANGE_MAX_BYTES bytes. A span
        that a multi-range answer does not cover (the server sent 200, a single part or ignored the request) is read
        with its own Range request, at most RANGE_CONCURRENCY at once. Any failure is raised; nothing is partial."""
        spans = sorted(set(spans))
        if any(s < 0 or n <= 0 or s + n > total for s, n in spans) \
                or any(a[0] + a[1] > b[0] for a, b in zip(spans, spans[1:])):
            raise InvalidArgumentError("invalid compressed Range bounds")
        out, missing, group = {}, [], []
        groups = []
        for span in spans:
            if group and (len(group) == MULTI_RANGE_MAX or sum(n for _, n in group) + span[1] > MULTI_RANGE_MAX_BYTES):
                groups.append(group)
                group = []
            group.append(span)
        if group:
            groups.append(group)
        for group in groups:
            if len(group) == 1:
                missing.extend(group)
                continue
            parts = self._multi_range(url, _Multi(group, total))
            for s, n in group:
                part = next(((p, data) for p, data in parts if p <= s and s + n <= p + len(data)), None)
                if part is None:
                    missing.append((s, n))
                else:
                    out[s] = part[1][s - part[0]:s - part[0] + n]
        if len(missing) == 1:
            out[missing[0][0]] = self.range(url, missing[0][0], missing[0][1], total)
        elif missing:
            with ThreadPoolExecutor(max_workers=min(RANGE_CONCURRENCY, len(missing))) as pool:
                for (s, _), data in zip(missing, pool.map(lambda span: self.range(url, span[0], span[1], total), missing)):
                    out[s] = data
        return out

    def _multi_range(self, url, multi):
        """The parts of one multi-range answer: [(start, bytes)], or [] when the server did not send 206 or sent more
        bytes than the spans and their part headers need."""
        headers = {"Range": multi.header, "Accept-Encoding": "identity"}
        for attempt in range(ATTEMPTS):
            try:
                response = self._follow(url, headers, None, False, multi)
                break
            except _Retry as error:
                if attempt + 1 == ATTEMPTS:
                    raise error.error from error
                time.sleep(max(BACKOFF_S[attempt], error.retry_after or 0))
        if response.status != 206 or response.body is None:
            return []
        content_type = response.headers.get("content-type", "")
        if not content_type.lower().startswith("multipart/byteranges"):
            span = _content_range(response.headers.get("content-range"), multi.total)
            if span is None or span[1] != len(response.body):
                raise NetworkError(f"invalid multi-range response for {url}", url=url, status=206)
            return [(span[0], response.body)]
        try:
            return multipart_byteranges(response.body, content_type, multi.total)
        except ValueError as error:
            raise NetworkError(f"invalid multipart/byteranges response for {url}: {error}", url=url, status=206) from error

    def get(self, url: str, *, headers=None, accept_gzip=False, sink=None) -> Response:
        """GET with retries (3 attempts; waits 1 s and 2 s; Retry-After up to 60 s). 304 and 404 are returned,
        never retried. With ``sink`` (a binary file opened for writing), the decoded body streams into it and
        Response.sha256/size describe it."""
        h = dict(headers or {})
        if accept_gzip:
            h["Accept-Encoding"] = "gzip"
        else:
            h["Accept-Encoding"] = "identity"
        last = None
        for attempt in range(ATTEMPTS):
            if sink is not None:
                sink.seek(0)
                sink.truncate()
            try:
                r = self._follow(url, h, sink, accept_gzip)
                self.log.debug("GET %s -> %s", redact_credentials(url), r.status)
                return r
            except _SinkError as e:
                raise e.error from None  # a local write failed (ENOSPC, EIO): the caller's io/cache error
            except _Retry as e:
                last = e.error
                if attempt + 1 < ATTEMPTS:
                    wait = BACKOFF_S[attempt]
                    if e.retry_after is not None:
                        wait = max(wait, e.retry_after)
                    self.log.debug("GET %s failed (%s); retry in %.1f s", redact_credentials(url), e.error, wait)
                    time.sleep(wait)
        raise last


class _Gunzip:
    """Decode a gzip body of one or more members (RFC 1952 allows several, one after another). Zero bytes after a
    member are padding and are skipped, as gzip.decompress does."""

    def __init__(self):
        self._d = zlib.decompressobj(16 + zlib.MAX_WBITS)
        self._between = False  # a member has ended: zero padding or the next member may follow

    def decompress(self, data: bytes) -> bytes:
        out = []
        while data:
            if self._between:
                data = data.lstrip(b"\0")
                if not data:
                    break
                self._d = zlib.decompressobj(16 + zlib.MAX_WBITS)
                self._between = False
            out.append(self._d.decompress(data))
            if not self._d.eof:
                break
            data = self._d.unused_data
            self._between = True
        return b"".join(out)

    def finish(self):
        """The rest of the output, or None when the last member is cut short."""
        if self._between:
            return b""
        tail = self._d.flush()
        return tail if self._d.eof else None


def _proxy_auth(p) -> dict:
    """Proxy-Authorization for the user:password in a proxy URL (percent-decoded), or no header."""
    if p.username is None:
        return {}
    cred = f"{unquote(p.username)}:{unquote(p.password or '')}".encode("utf-8")
    return {"Proxy-Authorization": "Basic " + base64.b64encode(cred).decode("ascii")}


def _write(sink, data: bytes) -> None:
    try:
        sink.write(data)
    except OSError as e:
        raise _SinkError(e) from e


def gunzip(data: bytes) -> bytes:
    return gzip.decompress(data)

