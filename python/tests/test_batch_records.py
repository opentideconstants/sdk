"""Station records read over the network come in batches (python -m unittest discover -s python/tests).
A discovery query tells the BGZF source the records it reads, and a network read brings the uncached ones in
multi-range requests. Each record is still checked and cached alone, and a server that does not send
multipart/byteranges gets one Range request per span, a few at once."""
import gzip
import hashlib
import json
import re
import struct
import tempfile
import threading
import unittest
from pathlib import Path
from unittest import mock

from test_unit import GOOD, _Server, _bgzf_member

import opentideconstants as otc
from opentideconstants import _bgzf, _release

D = "20991231.2"
ARCHIVE = f"OTC_{D}.jsonl.gz"


def _sha(data):
    return hashlib.sha256(data).hexdigest()


def _dump(station):
    """A station's raw record as JSON text (raw is read-only mappings and tuples)."""
    return json.dumps(station.raw, sort_keys=True, default=lambda v: dict(v) if hasattr(v, "keys") else list(v))


def _blocks_fixture(root):
    """The good fixture as a BGZF release with one member per JSONL line, served from a pointer."""
    native = GOOD / f"OTC_{D}.jsonl"
    meta_path = GOOD / f"OTC_{D}.meta.json"
    meta = json.loads(meta_path.read_bytes())
    conv, lic = _release._refs(meta, str(meta_path))
    index_path = root / "index-v1.json"
    _release._stream_index(native, conv, lic, index_path)
    index_bytes = index_path.read_bytes()
    index = json.loads(index_bytes)
    raw = native.read_bytes()
    entries = sorted(index["stations"], key=lambda e: e["offset"])
    members, rows, pairs, physical = [], [], [], 0
    for i, e in enumerate(entries):
        member = _bgzf_member(raw[e["offset"]:e["offset"] + e["length"] + 1])
        if i:
            pairs.append((physical, e["offset"]))
        rows.append({"station_id": e["station_id"], "offset": e["offset"], "length": e["length"],
                     "sha256": _sha(raw[e["offset"]:e["offset"] + e["length"]]),
                     "bgzf_virtual_offset": str(physical * 65536), "compressed_offset": physical,
                     "compressed_length": len(member), "block_count": 1})
        members.append(member)
        physical += len(member)
    assert entries[-1]["offset"] + entries[-1]["length"] + 1 == len(raw)
    archive = b"".join(members)
    _, gzi, directory_name, discovery, metadata = _bgzf.names(D)
    assets = {ARCHIVE: archive, gzi: struct.pack("<Q", len(pairs)) + b"".join(struct.pack("<QQ", *p) for p in pairs),
              discovery: gzip.compress(index_bytes), metadata: meta_path.read_bytes()}
    directory = {key: index[key] for key in ("index_version", "datestamp", "jsonl", "jsonl_sha256", "jsonl_size")}
    directory.update(bgzf={"filename": ARCHIVE, "sha256": _sha(archive), "bytes": len(archive),
                           "gzi_filename": gzi, "gzi_sha256": _sha(assets[gzi])},
                     record_checksum_scope="exact native record excluding LF",
                     provenance={"existing_index_sha256": _sha(index_bytes), "metadata_sha256": _sha(assets[metadata]),
                                 "sealed_final_sha256": "0" * 64},
                     stations=rows)
    assets[directory_name] = gzip.compress(json.dumps(directory).encode())
    assets[f"OTC_{D}.sha256"] = "".join(f"{_sha(data)}  {name}\n" for name, data in sorted(assets.items())).encode()
    pointer = {"datestamp": D, "format_version": meta["format_version"],
               "min_reader_version": meta["release"]["min_reader_version"],
               "files": [{"name": name, "url": name, "sha256": _sha(data), "size": len(data)}
                         for name, data in sorted(assets.items())]}
    assets["OTC_latest-f1.json"] = json.dumps(pointer).encode()
    return assets, rows


class _Archive:
    """The archive's answers. mode: "multipart" (RFC 9110 multipart/byteranges), "ignore" (a multi-range request gets
    200 and the whole file), "corrupt-one" (a multipart answer with the last part's last byte flipped) or
    "corrupt-all" (every part of a multipart answer flipped). A single Range is always answered correctly."""

    def __init__(self, archive, mode):
        self.archive, self.mode = archive, mode
        self.ranges = []  # the Range header of each archive request
        self.active = self.peak = 0
        self.lock = threading.Lock()

    def __call__(self, headers):
        value = headers.get("Range")
        self.ranges.append(value)
        with self.lock:
            self.active += 1
            self.peak = max(self.peak, self.active)
        try:
            return self.answer(value)
        finally:
            with self.lock:
                self.active -= 1

    def answer(self, value):
        archive, total = self.archive, len(self.archive)
        if value is None:
            return 200, {}, archive
        spans = [tuple(map(int, s.split("-"))) for s in value.removeprefix("bytes=").split(",")]
        if len(spans) == 1:
            start, end = spans[0]
            if self.mode == "ignore":
                threading.Event().wait(0.05)  # the requests overlap, so the bound on them is observable
            return 206, {"Content-Range": f"bytes {start}-{end}/{total}"}, archive[start:end + 1]
        if self.mode == "ignore":
            return 200, {}, archive
        boundary = "otc-test-boundary"
        body = b""
        for i, (start, end) in enumerate(spans):
            data = bytearray(archive[start:end + 1])
            if self.mode == "corrupt-all" or self.mode == "corrupt-one" and i == len(spans) - 1:
                data[-1] ^= 0xFF
            body += (f"\r\n--{boundary}\r\nContent-Type: application/gzip\r\n"
                     f"Content-Range: bytes {start}-{end}/{total}\r\n\r\n").encode() + bytes(data)
        body += f"\r\n--{boundary}--\r\n".encode()
        return 206, {"Content-Type": f"multipart/byteranges; boundary={boundary}"}, body


class BatchedRecordsTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.assets, self.rows = _blocks_fixture(self.root)
        # one range per member: without this the fixture's adjacent members are read as one range
        patch = mock.patch.object(_bgzf, "MERGE_GAP", -1, create=True)
        patch.start()
        self.addCleanup(patch.stop)
        self.addCleanup(self.tmp.cleanup)
        with otc.OpenTideConstants(file=GOOD / f"OTC_{D}.json", mode="eager") as local:
            self.expected = [_dump(s) for s in local.bbox(south=-90, west=-180, north=90, east=180)]
        # the world bbox reads every active station's record: its eligibility, then the stations it returns
        lines = (GOOD / f"OTC_{D}.jsonl").read_text().splitlines()
        self.active = sum(1 for line in lines if json.loads(line).get("status") == "active")

    def serve(self, mode):
        archive = _Archive(self.assets[ARCHIVE], mode)
        script = {"/" + name: (200, {}, data) for name, data in self.assets.items()}
        script["/" + ARCHIVE] = archive
        server = _Server(script=script)
        self.addCleanup(server.close)
        return server, archive

    def records(self, cache):
        """The cached station records: each file's name is the SHA-256 of its bytes."""
        files = list((cache / "v1" / "releases" / D / "station-records").glob("*.json"))
        for path in files:
            self.assertEqual(path.stem, _sha(path.read_bytes()), path)
        return {path.stem for path in files}

    def query(self, server, cache):
        with otc.OpenTideConstants(base_url=server.url, cache_dir=cache) as client:
            return [_dump(s) for s in client.bbox(south=-90, west=-180, north=90, east=180)]

    def test_discovery_reads_its_records_in_one_multi_range_request(self):
        server, archive = self.serve("multipart")
        cache = self.root / "cache"
        self.assertEqual(self.query(server, cache), self.expected)
        self.assertEqual(len(archive.ranges), 1, archive.ranges)
        self.assertEqual(archive.ranges[0].count(","), self.active - 1)
        self.assertEqual(len(self.records(cache)), self.active)

    def test_server_that_ignores_multi_range_gets_bounded_single_ranges(self):
        server, archive = self.serve("ignore")
        cache = self.root / "cache"
        self.assertEqual(self.query(server, cache), self.expected)
        multi = [r for r in archive.ranges if "," in r]
        self.assertEqual(len(multi), 1, archive.ranges)
        single = [r for r in archive.ranges if "," not in r]
        self.assertEqual(sorted(single), sorted(f"bytes={a}-{b}" for a, b in
                                                (map(int, s.split("-")) for s in multi[0][6:].split(","))))
        self.assertGreater(archive.peak, 1)
        self.assertLessEqual(archive.peak, 8)
        self.assertEqual(len(self.records(cache)), self.active)

    def test_a_corrupt_part_is_not_cached_and_is_read_again(self):
        server, archive = self.serve("corrupt-one")
        cache = self.root / "cache"
        self.assertEqual(self.query(server, cache), self.expected)
        self.assertEqual(sum(1 for r in archive.ranges if "," in r), 1, archive.ranges)
        # the corrupt record came again in a Range of its own, and only its checked bytes are cached
        self.assertEqual(sum(1 for r in archive.ranges if "," not in r), 1, archive.ranges)
        self.assertEqual(len(self.records(cache)), self.active)

    def test_a_corrupt_record_that_the_query_needs_is_a_checksum_error(self):
        server, archive = self.serve("corrupt-all")
        cache = self.root / "cache"
        with self.assertRaises(otc.ChecksumError):
            self.query(server, cache)
        self.assertTrue(any("," in r for r in archive.ranges), archive.ranges)
        self.assertEqual(self.records(cache), set())


class MultipartTest(unittest.TestCase):
    def test_parts_and_bad_bodies(self):
        from opentideconstants._http import multipart_byteranges
        body = (b"\r\n--b\r\nContent-Range: bytes 0-2/10\r\n\r\nabc\r\n--b\r\ncontent-range: bytes 5-6/10\r\n\r\nxy"
                b"\r\n--b--\r\n")
        self.assertEqual(multipart_byteranges(body, "multipart/byteranges; boundary=b", 10), [(0, b"abc"), (5, b"xy")])
        self.assertEqual(multipart_byteranges(body, 'multipart/byteranges; boundary="b"', 10), [(0, b"abc"), (5, b"xy")])
        for bad, total in ((body, 11), (body.replace(b"abc", b"ab"), 10), (body[:-8], 10),
                           (body.replace(b"0-2", b"2-0"), 10)):
            with self.subTest(bad=bad, total=total), self.assertRaises(ValueError):
                multipart_byteranges(bad, "multipart/byteranges; boundary=b", total)
        with self.assertRaises(ValueError):
            multipart_byteranges(body, "multipart/byteranges", 10)


if __name__ == "__main__":
    unittest.main()
