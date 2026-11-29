"""Bounded fingerprints for the fixed fields of historical offset records."""
import hashlib
import math
import struct

_DOMAIN = b'OTC-HISTORICAL-FIXED-V1\0'
_ANCHORS = {
    'noaa-2020-atlantic-table2-2513': 'b1e50c3627bc23655796779d408e5e6a64118ad067c8a1b7aaf3bac4aadcd160',
    'noaa-2020-pacific-table2-517': 'd852f7cc264fd813be51c05fabf7d1981b2db4965a3648da94c0a2dedc5ec185',
}
_TOP = ('offset_id', 'source', 'source_type', 'source_version', 'source_record_id', 'qc_status',
        'reference_station_id', 'height_adjusted_type', 'time_offset_high_min', 'time_offset_low_min',
        'height_offset_high', 'height_offset_low', 'datum')
_VINTAGE = ('publication_year', 'source_lifecycle', 'current_validity', 'current_accuracy', 'removal_events')
_PROVENANCE = ('source_manifest_sha256', 'book', 'annual_table_row', 'printed_page', 'pdf_page', 'raw_row_text')


def _encode(value):
    if value is None:
        return b'Z'
    if isinstance(value, bool):
        return b'T' if value else b'F'
    if isinstance(value, (int, float)):
        number = float(value)
        if not math.isfinite(number):
            raise ValueError('nonfinite number')
        return b'N' + struct.pack('>d', 0.0 if number == 0 else number)
    if isinstance(value, str):
        data = value.encode('utf-8')
        return b'S' + struct.pack('>I', len(data)) + data
    if isinstance(value, list):
        return b'A' + struct.pack('>I', len(value)) + b''.join(_encode(item) for item in value)
    if isinstance(value, dict) and all(isinstance(key, str) for key in value):
        keys = sorted(value, key=lambda key: key.encode('utf-8'))
        return b'O' + struct.pack('>I', len(keys)) + b''.join(_encode(key) + _encode(value[key]) for key in keys)
    raise ValueError('not JSON')


def matches(data):
    """Match only the source-bound fixed projection, leaving dynamic checks to the caller."""
    try:
        anchor = _ANCHORS.get(data['offset_id'])
        if anchor is None:
            return False
        vintage = data['vintage']
        provenance = data['provenance']
        projected = {key: data[key] for key in _TOP}
        projected['vintage'] = {key: vintage[key] for key in _VINTAGE}
        projected['provenance'] = {key: provenance[key] for key in _PROVENANCE}
        for key, fields in (('id_crosswalk', ('legacy_id', 'status', 'modern_alias_verified')),
                            ('reference_binding', ('noaa_id', 'station_id', 'mapping_status'))):
            projected['provenance'][key] = {field: provenance[key][field] for field in fields}
        return hashlib.sha256(_DOMAIN + _encode(projected)).hexdigest() == anchor
    except (KeyError, TypeError, ValueError, OverflowError, UnicodeError, struct.error):
        return False
