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
        lines = (GOOD / f"OTC_{D}.jsonl").read_text(encoding="utf-8").splitlines()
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


    def ids(self, archive, request):
        """The station ids of one archive request's ranges."""
        by_start = {row["compressed_offset"]: row["station_id"] for row in self.rows}
        return [by_start[int(span.split("-")[0])] for span in request.removeprefix("bytes=").split(",")]

    def test_a_reference_station_comes_with_its_subordinate(self):
        server, archive = self.serve("multipart")
        with otc.OpenTideConstants(base_url=server.url, cache_dir=self.root / "cache") as client:
            hits = client.near(lat=37.772, lon=-122.3, radius_km=1)
        self.assertEqual([h.station.station_id for h in hits], ["OTC-T-0003"])
        # OTC-T-0003 is a subordinate of OTC-T-0001, 15 km away, whose record its station reads
        self.assertEqual([self.ids(archive, r) for r in archive.ranges], [["OTC-T-0001", "OTC-T-0003"]])

    def test_a_batch_holds_only_what_the_query_can_use(self):
        server, archive = self.serve("multipart")
        with otc.OpenTideConstants(base_url=server.url, cache_dir=self.root / "cache") as client:
            self.assertEqual(client.nearest(lat=21.3, lon=-157.9).station.station_id, "OTC-T-0020")
            self.assertEqual([self.ids(archive, r) for r in archive.ranges], [["OTC-T-0020"]])
            del archive.ranges[:]
            norway = client.bbox(south=-90, west=-180, north=90, east=180, country="NOR")
            self.assertEqual([s.station_id for s in norway], ["OTC-T-0006", "OTC-T-0011"])
            self.assertEqual([self.ids(archive, r) for r in archive.ranges], [["OTC-T-0006", "OTC-T-0011"]])

    def test_each_thread_has_its_own_hint(self):
        server, _ = self.serve("multipart")
        with otc.OpenTideConstants(base_url=server.url, cache_dir=self.root / "cache") as client:
            source = client.release._fh
            source.hint([row["offset"] for row in self.rows])
            try:
                seen = []
                other = threading.Thread(target=lambda: seen.append(source._following(self.rows[0])))
                other.start()
                other.join()
                self.assertEqual(seen, [[]])
                self.assertEqual(len(source._following(self.rows[0])), len(self.rows) - 1)
            finally:
                source.hint(())


class _Spans:
    """A file served for Range requests. mode: "shuffled" (the parts in reverse order), "omit" (the last part left
    out), "extra" (a part that was not asked for first), "oversized" (one part from the first start to the last
    end, the bytes between included), "refuse" (416), "merged" (one 206 part, not multipart, that covers every
    span). A single Range is always answered correctly."""

    def __init__(self, data, mode):
        self.data, self.mode, self.ranges = data, mode, []

    def __call__(self, headers):
        value = headers.get("Range")
        self.ranges.append(value)
        data, total = self.data, len(self.data)
        spans = [tuple(map(int, s.split("-"))) for s in value.removeprefix("bytes=").split(",")]
        if len(spans) == 1:
            start, end = spans[0]
            return 206, {"Content-Range": f"bytes {start}-{end}/{total}"}, data[start:end + 1]
        if self.mode == "refuse":
            return 416, {"Content-Range": f"bytes */{total}"}, b""
        if self.mode == "merged":
            start, end = spans[0][0], spans[-1][1]
            return 206, {"Content-Range": f"bytes {start}-{end}/{total}"}, data[start:end + 1]
        if self.mode == "oversized":
            spans = [(spans[0][0], spans[-1][1])]
        elif self.mode == "shuffled":
            spans = spans[::-1]
        elif self.mode == "omit":
            spans = spans[:-1]
        elif self.mode == "extra":
            spans = [(total - 10, total - 1)] + spans
        body = b"".join(f"\r\n--b\r\nContent-Range: bytes {a}-{b}/{total}\r\n\r\n".encode() + data[a:b + 1]
                        for a, b in spans) + b"\r\n--b--\r\n"
        return 206, {"Content-Type": "multipart/byteranges; boundary=b"}, body


class TransportTest(unittest.TestCase):
    DATA = bytes(range(256)) * 400
    # three spans with 40 000 bytes between them: a part that brings those bytes is far over the size cap
    SPANS = [(100, 50), (40_000, 60), (80_000, 70)]

    def read(self, mode):
        spans = _Spans(self.DATA, mode)
        server = _Server(script={"/f": spans})
        self.addCleanup(server.close)
        from opentideconstants._http import Http
        got = Http(user_agent="test").ranges(server.url + "f", self.SPANS, len(self.DATA))
        self.assertEqual(got, {s: self.DATA[s:s + n] for s, n in self.SPANS})
        return spans.ranges

    def test_parts_out_of_order(self):
        self.assertEqual(len(self.read("shuffled")), 1)

    def test_a_part_left_out_is_read_alone(self):
        ranges = self.read("omit")
        self.assertEqual(ranges[1:], ["bytes=80000-80069"])

    def test_a_part_not_asked_for_is_ignored(self):
        self.assertEqual(len(self.read("extra")), 1)

    def test_an_oversized_answer_falls_back_to_single_ranges(self):
        self.assertEqual(sorted(self.read("oversized")[1:]), ["bytes=100-149", "bytes=40000-40059", "bytes=80000-80069"])

    def test_a_refused_multi_range_falls_back_to_single_ranges(self):
        self.assertEqual(len(self.read("refuse")), 4)

    def test_one_part_that_covers_every_span(self):
        spans = [(100, 50), (200, 60), (300, 70)]
        server = _Server(script={"/f": _Spans(self.DATA, "merged")})
        self.addCleanup(server.close)
        from opentideconstants._http import Http
        got = Http(user_agent="test").ranges(server.url + "f", spans, len(self.DATA))
        self.assertEqual(got, {s: self.DATA[s:s + n] for s, n in spans})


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
