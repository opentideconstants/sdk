"""Real ephemeral fixture PKI, strict revocation, and responder lifecycle."""
from __future__ import annotations

import http.client
import socket
import subprocess
import sys
import threading
import time

import pytest

from _util import CONF

sys.path.insert(0, str(CONF))
import server  # noqa: E402


def openssl(*args, cwd=None):
    return subprocess.run(["openssl", *map(str, args)], cwd=cwd, capture_output=True, text=True, timeout=15)


def verify(directory, certificate="leaf.pem", *options):
    result = openssl("verify", "-x509_strict", "-crl_check_all", "-crl_download", "-no-CApath", "-no-CAstore",
                     "-CAfile", directory / "ca.pem", *options, directory / certificate)
    print(f"strict CRL verification {certificate}: exit {result.returncode}\n{result.stdout}{result.stderr}")
    return result


@pytest.fixture
def tls_server():
    fixture = server.FixtureServer().start()
    try:
        yield fixture.start_tls()
    finally:
        fixture.shutdown()


def test_current_fixture_passes_strict_full_chain_revocation(tls_server):
    for certificate in ("leaf.pem", "ca.pem"):
        result = verify(tls_server._tls_dir, certificate)
        assert result.returncode == 0, result.stdout + result.stderr


def test_revoked_leaf_is_rejected(tls_server):
    directory = tls_server._tls_dir
    for args in (("ca", "-config", "ca.cnf", "-revoke", "leaf.pem", "-batch"),
                 ("ca", "-gencrl", "-config", "ca.cnf", "-out", "ca.crl.pem", "-batch"),
                 ("crl", "-in", "ca.crl.pem", "-outform", "DER", "-out", "ca.crl")):
        result = openssl(*args, cwd=directory)
        assert result.returncode == 0, result.stdout + result.stderr
    result = verify(directory)
    assert result.returncode != 0 and "certificate revoked" in result.stderr, result.stdout + result.stderr


@pytest.mark.parametrize("material", ["invalid_signature", "expired"])
def test_invalid_or_expired_crls_are_rejected(tls_server, material):
    directory = tls_server._tls_dir
    options = ()
    if material == "invalid_signature":
        crl = bytearray((directory / "ca.crl").read_bytes())
        crl[-1] ^= 1
        (directory / "ca.crl").write_bytes(crl)
        message = "CRL signature failure"
    else:
        # CRLs last one day; the unchanged certificates last two days.
        options = ("-attime", str(int(time.time()) + 36 * 60 * 60))
        message = "CRL has expired"
    result = verify(directory, "leaf.pem", *options)
    assert result.returncode != 0 and message in result.stderr, result.stdout + result.stderr


def test_unavailable_crl_is_rejected_and_shutdown_cleans_up(tls_server):
    directory = tls_server._tls_dir
    threads = (tls_server._crl_thread, tls_server._tls_thread)
    addresses = (tls_server._crl_httpd.server_address, tls_server._tls_httpd.server_address)
    (directory / "ca.crl").unlink()
    result = verify(directory)
    assert result.returncode != 0 and "unable to get certificate CRL" in result.stderr, result.stdout + result.stderr
    assert len(tls_server.errors) == 1 and "CRL responder:" in tls_server.errors[0]
    tls_server.shutdown()
    assert not directory.exists() and all(not thread.is_alive() for thread in threads)
    for address in addresses:
        with socket.socket() as connection:
            connection.settimeout(1)
            assert connection.connect_ex(address) != 0


def test_crl_listener_is_loopback_public_only_and_separate_from_data_rules(tls_server):
    address = tls_server._crl_httpd.server_address
    assert address[0] == "127.0.0.1"
    url = f"http://127.0.0.1:{address[1]}/ca.crl"
    for certificate in ("leaf.pem", "ca.pem"):
        result = openssl("x509", "-in", tls_server._tls_dir / certificate, "-noout", "-ext", "crlDistributionPoints")
        assert result.returncode == 0 and url in result.stdout, result.stdout + result.stderr
    tls_server.set_rules([{"match": ".*", "action": "status", "status": 503}])
    for path in ("/ca.crl", "/", "/ca.key", "/leaf.key", "/ca.cnf", "/index.txt"):
        connection = http.client.HTTPConnection(*address, timeout=2)
        try:
            connection.request("GET", path)
            response = connection.getresponse()
            body = response.read()
            if path == "/ca.crl":
                assert response.status == 200 and response.getheader("Content-Type") == "application/pkix-crl"
                assert body == (tls_server._tls_dir / "ca.crl").read_bytes()
            else:
                assert response.status == 404
        finally:
            connection.close()
    assert tls_server.log.entries() == [] and tls_server.errors == []


@pytest.mark.parametrize("failure", ["missing_openssl", "tls_thread_start"])
def test_partial_startup_closes_bound_listeners_and_removes_pki(monkeypatch, tmp_path, failure):
    fixture = server.FixtureServer()
    listeners = []
    addresses = []
    real_server = server._ThreadingServer
    real_start = threading.Thread.start

    def record_listener(*args):
        listener = real_server(*args)
        listeners.append(listener)
        addresses.append(listener.server_address)
        return listener

    def start(thread):
        if thread is fixture._tls_thread:
            raise RuntimeError("test TLS thread start failure")
        return real_start(thread)

    monkeypatch.setattr(server, "_ThreadingServer", record_listener)
    monkeypatch.setattr(server.tempfile, "tempdir", str(tmp_path))
    if failure == "missing_openssl":
        monkeypatch.setenv("PATH", str(tmp_path))
        expected = FileNotFoundError
    else:
        monkeypatch.setattr(threading.Thread, "start", start)
        expected = RuntimeError
    try:
        with pytest.raises(expected):
            fixture.start_tls()
        assert fixture._tls_dir is None and fixture._crl_thread is None and fixture._tls_thread is None
        assert list(tmp_path.iterdir()) == []
        assert all(listener.fileno() == -1 for listener in listeners)
        for address in addresses:
            with socket.socket() as connection:
                connection.settimeout(1)
                assert connection.connect_ex(address) != 0
    finally:
        fixture.shutdown()
