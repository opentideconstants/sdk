"""Private authenticated BGZF logical spans; no decompressed native dataset cache."""
from __future__ import annotations

import bisect
import gzip
import hashlib
import io
import json
import re
import struct
import threading
import zlib
from contextlib import nullcontext
from pathlib import Path

from ._errors import ChecksumError, FileError, InvalidReleaseError, OfflineError

_SHA = re.compile(r"[0-9a-f]{64}\Z")
_ROW_KEYS = {"station_id", "offset", "length", "sha256", "bgzf_virtual_offset",
             "compressed_offset", "compressed_length", "block_count"}
# A record read over the network brings at most this many uncached records that the running query will read next
# (Source.hint), in multi-range requests; compressed spans closer than MERGE_GAP bytes are read as one range.
BATCH_RECORDS = 64
MERGE_GAP = 16 << 10


def names(datestamp):
    base = f"OTC_{datestamp}"
    return (base + ".jsonl.gz", base + ".jsonl.gz.gzi", base + ".station-index.json.gz",
            base + ".index-v1.json.gz", base + ".meta.json")


def declared(rows, datestamp):
    _, gzi, directory, _, _ = names(datestamp)
    return gzi in rows or directory in rows


def _integer(value, minimum=0):
    return isinstance(value, int) and not isinstance(value, bool) and minimum <= value <= 2**53 - 1


def parse_gzi(data, archive_size, logical_size):
    if len(data) < 8 or len(data) != 8 + struct.unpack_from("<Q", data)[0] * 16:
        raise InvalidReleaseError("BGZF GZI count does not match its bytes")
    pairs = [(0, 0)]
    for compressed, logical in struct.iter_unpack("<QQ", data[8:]):
        if not pairs[-1][0] < compressed < archive_size or not pairs[-1][1] < logical < logical_size:
            raise InvalidReleaseError("BGZF GZI starts are not increasing or in bounds")
        pairs.append((compressed, logical))
    return pairs


def decode_blocks(data, skip, length, block_count):
    """Inflate individual bounded gzip members, checking CRC and exact member boundaries."""
    position = 0
    output = bytearray()
    count = 0
    while position < len(data):
        if data[position:position + 4] != b"\x1f\x8b\x08\x04" or position + 12 > len(data):
            raise ChecksumError("invalid BGZF member header")
        extra_length = struct.unpack_from("<H", data, position + 10)[0]
        extra_end = position + 12 + extra_length
        if extra_end > len(data):
            raise ChecksumError("truncated BGZF extra fields")
        cursor, size = position + 12, None
        while cursor + 4 <= extra_end:
            tag = data[cursor:cursor + 2]
            field_length = struct.unpack_from("<H", data, cursor + 2)[0]
            cursor += 4
            if cursor + field_length > extra_end:
                raise ChecksumError("invalid BGZF extra field length")
            if tag == b"BC":
                if field_length != 2 or size is not None:
                    raise ChecksumError("invalid BGZF BC field")
                size = struct.unpack_from("<H", data, cursor)[0] + 1
            cursor += field_length
        if cursor != extra_end or size is None or size < extra_length + 20 or position + size > len(data):
            raise ChecksumError("invalid BGZF member size")
        try:
            inflater = zlib.decompressobj(31)
            block = inflater.decompress(data[position:position + size], 65537)
            if len(block) > 65536 or not inflater.eof or inflater.unused_data or inflater.unconsumed_tail:
                raise ChecksumError("BGZF member exceeds its decoded bound or has trailing bytes")
        except zlib.error as error:
            raise ChecksumError(f"BGZF member checksum or inflate failed: {error}") from error
        if skip >= len(block):
            skip -= len(block)
        else:
            remaining = length - len(output)
            output.extend(block[skip:skip + remaining])
            skip = 0
        position += size
        count += 1
    if count != block_count or len(output) != length or skip:
        raise ChecksumError("BGZF record length or block count does not match")
    return bytes(output)


class _JSONStream:
    """Read bootstrap station arrays one row at a time, retaining only the admitted graph."""
    def __init__(self, stream):
        self.stream, self.buffer, self.position, self.total = stream, "", 0, 0
        self.eof = False
        self.decoder = json.JSONDecoder()

    def more(self):
        self.buffer = self.buffer[self.position:]
        self.position = 0
        chunk = self.stream.read(65536)
        self.total += len(chunk)
        if self.total > 64 * 1024 * 1024:
            raise InvalidReleaseError("BGZF bootstrap exceeds its decoded bound")
        self.eof = not chunk
        self.buffer += chunk

    def next(self):
        while True:
            while self.position < len(self.buffer) and self.buffer[self.position] in " \t\r\n":
                self.position += 1
            if self.position < len(self.buffer):
                return self.buffer[self.position]
            if self.eof:
                return ""
            self.more()

    def take(self, token):
        if self.next() != token:
            raise InvalidReleaseError(f"BGZF bootstrap expected {token!r}")
        self.position += 1

    def value(self):
        self.next()
        while True:
            try:
                result, end = self.decoder.raw_decode(self.buffer, self.position)
                if not self.eof and (end == len(self.buffer) or self.buffer[end] not in " \t\r\n,]}:"):
                    self.more()
                    continue
                self.position = end
                return result
            except ValueError as error:
                if self.eof:
                    raise InvalidReleaseError(f"invalid BGZF bootstrap JSON: {error}") from error
                self.more()

    def document(self):
        self.take("{")
        result = {}
        if self.next() != "}":
            while True:
                key = self.value()
                if not isinstance(key, str) or key in result:
                    raise InvalidReleaseError("BGZF bootstrap object has invalid or repeated keys")
                self.take(":")
                if key == "stations":
                    self.take("[")
                    values = []
                    if self.next() != "]":
                        while True:
                            values.append(self.value())
                            if self.next() != ",":
                                break
                            self.take(",")
                    self.take("]")
                    result[key] = values
                else:
                    result[key] = self.value()
                if self.next() != ",":
                    break
                self.take(",")
        self.take("}")
        if self.next():
            raise InvalidReleaseError("BGZF bootstrap has trailing JSON")
        return result


def _gzip_json(path):
    try:
        with gzip.open(path, "rt", encoding="utf-8") as stream:
            return _JSONStream(stream).document()
    except (OSError, EOFError, zlib.error, ValueError, RecursionError) as error:
        raise InvalidReleaseError(f"{path}: invalid compressed bootstrap: {error}") from error


def load_release(path, files, rows, *, http=None, url=None, offline=True, cache_records=False, local_archive=False, mode="stream",
                 commercial_only=False, commercial_basis="strict", historical_offsets_policy="fallback"):
    from . import _release
    from ._cache import atomic_write
    ds = path.name[4:-len(".jsonl.gz")]
    archive, gzi_name, directory_name, discovery_name, meta_name = names(ds)
    required = names(ds)
    if any(name not in rows for name in required):
        raise ChecksumError("BGZF release is missing a required manifest row")
    directory = _gzip_json(path.with_name(directory_name))
    if not isinstance(directory, dict) or directory.get("index_version") != 1 or directory.get("datestamp") != ds \
            or set(directory) != {"index_version", "datestamp", "jsonl", "jsonl_sha256", "jsonl_size", "bgzf",
                                  "record_checksum_scope", "provenance", "stations"}:
        raise InvalidReleaseError("invalid BGZF station directory identity")
    binding = directory.get("bgzf")
    provenance = directory.get("provenance")
    if not isinstance(binding, dict) or not isinstance(provenance, dict) \
            or set(binding) != {"filename", "sha256", "bytes", "gzi_filename", "gzi_sha256"} \
            or binding.get("filename") != archive or binding.get("gzi_filename") != gzi_name \
            or binding.get("sha256") != rows[archive] or binding.get("gzi_sha256") != rows[gzi_name] \
            or provenance.get("metadata_sha256") != rows[meta_name] \
            or not _integer(binding.get("bytes"), 1) or not _integer(directory.get("jsonl_size"), 1) \
            or not isinstance(directory.get("jsonl_sha256"), str) or not _SHA.fullmatch(directory["jsonl_sha256"]):
        raise ChecksumError("BGZF directory and manifest identities disagree")
    index_path = path.with_name("index-v1.json")
    logical_index_sha = provenance.get("existing_index_sha256")
    if not isinstance(logical_index_sha, str) or not _SHA.fullmatch(logical_index_sha):
        raise InvalidReleaseError("BGZF decoded discovery digest is missing")
    file_bundle = local_archive and not cache_records
    decoded = None
    if file_bundle or not index_path.is_file() or _release.file_sha256(index_path) != logical_index_sha:
        try:
            with gzip.open(path.with_name(discovery_name), "rb") as stream:
                decoded = stream.read(64 * 1024 * 1024 + 1)
            if len(decoded) > 64 * 1024 * 1024 or hashlib.sha256(decoded).hexdigest() != logical_index_sha:
                raise ChecksumError("BGZF decoded discovery checksum does not match")
            if not file_bundle:
                atomic_write(index_path, decoded)
                decoded = None
        except (OSError, EOFError, zlib.error) as error:
            raise InvalidReleaseError(f"BGZF discovery decoding failed: {error}") from error
    meta = _release._json(_release._read_bytes(path.with_name(meta_name)), meta_name)
    _release._check_meta(meta, meta_name)
    if meta.get("release", {}).get("datestamp") != ds:
        raise InvalidReleaseError("BGZF metadata datestamp does not match")
    conv, lic = _release._refs(meta, meta_name)
    # FILE inputs belong to the caller; only managed caches persist the decoded discovery.
    index_stream = (io.TextIOWrapper(io.BytesIO(decoded), encoding="utf-8") if decoded is not None
                    else index_path.open("r", encoding="utf-8"))
    with index_stream as stream:
        index = _JSONStream(stream).document()
    del decoded
    entries = _release._usable_index(index, directory.get("jsonl"), directory["jsonl_sha256"],
                                     directory["jsonl_size"], conv, lic, consume=True)
    if entries is None or index.get("datestamp") != ds:
        raise InvalidReleaseError("BGZF authenticated discovery index is invalid")
    del index
    pairs = parse_gzi(_release._read_bytes(path.with_name(gzi_name)), binding["bytes"], directory["jsonl_size"])
    source = Source(path, directory, entries, pairs, http=http, url=url, offline=offline, cache_records=cache_records,
                    local_archive=local_archive)
    try:
        release = _release.Release(meta=meta, entries=entries, files=files, mode="stream", jsonl=path,
                                index_path=index_path, source=source, commercial_only=commercial_only,
                                commercial_basis=commercial_basis, historical_offsets_policy=historical_offsets_policy)
        if mode == "eager":
            source.cache_records = False
            documents = [release._read_line(entry) for entry in entries]
            release._close()
            return _release._eager(meta, documents, files, commercial_only, commercial_basis, historical_offsets_policy)
        return release
    except BaseException:
        source.close()
        raise


class _Hint:
    """One query's hint: the record offsets it reads, in order, and how many records one batch may hold."""

    def __init__(self, offsets, window):
        self.offsets, self.window, self.cursor, self.at = offsets, window, 0, {}
        for i, offset in enumerate(offsets):
            self.at.setdefault(offset, i)


class Source:
    def __init__(self, path, directory, entries, pairs, *, http, url, offline, cache_records, local_archive):
        self.path, self.http, self.url = path, http, url
        self.offline, self.cache_records = offline, cache_records
        self.local_archive = local_archive
        self.total = directory["bgzf"]["bytes"]
        self.position = 0
        self.closed = False
        self.rows = {}
        self._hints = threading.local()
        logical_starts = [logical for _, logical in pairs]
        station_rows = directory.get("stations")
        if not isinstance(station_rows, list) or len(station_rows) != len(entries):
            raise InvalidReleaseError("BGZF directory and discovery station counts disagree")
        by_id = {entry["station_id"]: entry for entry in entries}
        seen = set()
        for row in station_rows:
            if not isinstance(row, dict) or set(row) != _ROW_KEYS:
                raise InvalidReleaseError("invalid BGZF station directory row")
            sid = row["station_id"]
            entry = by_id.get(sid) if isinstance(sid, str) else None
            if entry is None or sid in seen or any(row[key] != entry[key] for key in ("offset", "length")) \
                    or not all(_integer(row[key], 1 if key in ("length", "compressed_length", "block_count") else 0)
                               for key in ("offset", "length", "compressed_offset", "compressed_length", "block_count")) \
                    or not isinstance(row["sha256"], str) or not _SHA.fullmatch(row["sha256"]) \
                    or not isinstance(row["bgzf_virtual_offset"], str) \
                    or re.fullmatch(r"0|[1-9][0-9]*", row["bgzf_virtual_offset"]) is None:
                raise InvalidReleaseError("BGZF station directory span is invalid")
            block = bisect.bisect_right(logical_starts, row["offset"]) - 1
            last = bisect.bisect_right(logical_starts, row["offset"] + row["length"] - 1) - 1
            compressed, logical = pairs[block]
            physical_end = pairs[last + 1][0] if last + 1 < len(pairs) else None
            virtual = int(row["bgzf_virtual_offset"])
            if virtual >= 2**64 or virtual != compressed * 65536 + row["offset"] - logical \
                    or row["offset"] - logical >= 65536 or row["compressed_offset"] != compressed \
                    or row["compressed_offset"] + row["compressed_length"] > self.total \
                    or (physical_end is not None and row["compressed_length"] != physical_end - compressed) \
                    or (physical_end is None and row["compressed_offset"] + row["compressed_length"] <= pairs[last][0]) \
                    or row["block_count"] != last - block + 1:
                raise InvalidReleaseError("BGZF station directory disagrees with GZI")
            self.rows[row["offset"]] = (row, row["offset"] - logical)
            seen.add(sid)

    def hint(self, offsets, window=BATCH_RECORDS):
        """The record offsets that the calling thread's query reads, in order; () when it is done. A network read
        of one of them also reads up to window - 1 uncached ones after it, so a discovery query needs few
        requests. Returns the hint, whose window the query narrows as it finds stations, or None."""
        offsets = tuple(o for o in offsets if o in self.rows)
        self._hints.current = _Hint(offsets, window) if offsets else None
        return self._hints.current

    def _record_path(self, row):
        return self.path.parent / "station-records" / (row["sha256"] + ".json")

    def _following(self, row):
        """The uncached hinted rows after row (or after the last hinted read), at most window - 1 of them."""
        hint = getattr(self._hints, "current", None)
        if hint is None:
            return []
        at = hint.at.get(row["offset"])
        if at is None:
            at = hint.cursor
        else:
            hint.cursor = at
        out, seen = [], {row["offset"]}
        for offset in hint.offsets[at:]:
            if len(out) + 1 >= hint.window:
                break
            if offset in seen:
                continue
            seen.add(offset)
            other = self.rows[offset][0]
            if not self._record_path(other).is_file():
                out.append(other)
        return out

    def _fetch(self, row):
        """The compressed span of row. The uncached hinted records after it come in the same requests; each is
        checked as a single read is and cached. One that fails its check is not cached: the read that needs it
        fetches it again and raises."""
        from ._cache import atomic_write, ensure_dir
        batch = [row] + self._following(row) if self.cache_records else [row]
        if len(batch) == 1:
            return self.http.range(self.url, row["compressed_offset"], row["compressed_length"], self.total)
        merged = []
        for r in sorted(batch, key=lambda r: r["compressed_offset"]):
            start, end = r["compressed_offset"], r["compressed_offset"] + r["compressed_length"]
            if merged and start <= merged[-1][1] + MERGE_GAP:
                merged[-1][1] = max(merged[-1][1], end)
            else:
                merged.append([start, end])
        got = self.http.ranges(self.url, [(a, b - a) for a, b in merged], self.total)
        starts = [a for a, _ in merged]

        def span(r):
            a = merged[bisect.bisect_right(starts, r["compressed_offset"]) - 1][0]
            return got[a][r["compressed_offset"] - a:r["compressed_offset"] - a + r["compressed_length"]]

        for other in batch[1:]:
            _, skip = self.rows[other["offset"]]
            try:
                data = decode_blocks(span(other), skip, other["length"], other["block_count"])
            except (ChecksumError, InvalidReleaseError):
                continue
            path = self._record_path(other)
            if hashlib.sha256(data).hexdigest() == other["sha256"] and not path.is_file():
                ensure_dir(path.parent)
                atomic_write(path, data)
        return span(row)

    def seek(self, offset):
        if self.closed:
            raise ValueError("closed BGZF source")
        self.position = offset

    def read(self, length):
        if self.closed:
            raise ValueError("closed BGZF source")
        row, skip = self.rows[self.position]
        if length != row["length"]:
            raise InvalidReleaseError("BGZF source requires an exact authenticated record span")
        from ._cache import atomic_write, ensure_dir, lock_dir
        record_path = self._record_path(row)
        def cached():
            if not record_path.is_file():
                return None
            with record_path.open("rb") as stream:
                data = stream.read(length + 1)
            if len(data) != length or hashlib.sha256(data).hexdigest() != row["sha256"]:
                if self.offline:
                    raise ChecksumError("cached BGZF station record checksum does not match", file=str(record_path))
                record_path.unlink()
                return None
            return data
        data = cached() if self.cache_records else None
        if data is not None:
            return data
        record_lock = (nullcontext() if self.local_archive and not self.cache_records
                       else lock_dir(self.path.parent, "opentideconstants-python"))
        with record_lock:
            data = cached() if self.cache_records else None
            if data is not None:
                return data
            if self.local_archive:
                try:
                    with self.path.open("rb") as stream:
                        stream.seek(row["compressed_offset"])
                        compressed = stream.read(row["compressed_length"])
                except OSError as error:
                    raise FileError(f"cannot read {self.path}: {error}", path=str(self.path), cause=error) from error
            elif self.offline or self.http is None:
                raise OfflineError(f"offline, and station {row['station_id']} is not in the cache")
            else:
                compressed = self._fetch(row)
            data = decode_blocks(compressed, skip, length, row["block_count"])
            if hashlib.sha256(data).hexdigest() != row["sha256"]:
                raise ChecksumError("BGZF station record checksum does not match", expected=row["sha256"],
                                    actual=hashlib.sha256(data).hexdigest())
            if self.cache_records:
                ensure_dir(record_path.parent)
                atomic_write(record_path, data)
            return data

    def close(self):
        self.closed = True
