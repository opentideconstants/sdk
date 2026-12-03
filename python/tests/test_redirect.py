"""Station lookups follow tombstone merged_into links (tests/fixtures/redirect)."""
import os
import sys
import unittest
from datetime import datetime, timezone
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
if not os.environ.get("OTC_TEST_INSTALLED"):
    sys.path.insert(0, str(ROOT / "python" / "src"))

import opentideconstants as otc  # noqa: E402

REDIRECT = ROOT / "tests" / "fixtures" / "redirect"
OPENS = {"eager": dict(file=str(REDIRECT / "OTC_20991231.2.json"), mode="eager"),
         "stream": dict(file=str(REDIRECT / "OTC_20991231.2.jsonl"), mode="stream")}


class RedirectTest(unittest.TestCase):
    def each_client(self):
        for mode, options in OPENS.items():
            with self.subTest(mode=mode), otc.OpenTideConstants(**options) as c:
                yield c

    def assert_redirected(self, c, asked, survivor):
        for st in (c.station(asked), c.require_station(asked)):
            self.assertEqual((st.station_id, st.redirected_from), (survivor, asked))

    def test_direct_lookup_is_not_redirected(self):
        for c in self.each_client():
            self.assertIsNone(c.station("OTC-T-0001").redirected_from)
            self.assertIsNone(c.require_station("OTC-T-0001").redirected_from)

    def test_one_hop(self):
        for c in self.each_client():
            self.assert_redirected(c, "OTC-T-0005", "OTC-T-0001")
            # the redirected station is the survivor's data; == ignores redirected_from
            self.assertEqual(c.station("OTC-T-0005"), c.station("OTC-T-0001"))
            self.assertEqual(c.tombstone("OTC-T-0005").merged_into, "OTC-T-0001")
            self.assertIsNone(c.station("OTC-T-0001").redirected_from)  # the cached survivor is unchanged

    def test_multi_hop(self):
        for c in self.each_client():
            self.assert_redirected(c, "OTC-T-0901", "OTC-T-0001")   # 0901 -> 0902 -> 0005 -> 0001
            self.assert_redirected(c, "OTC-T-0931", "OTC-T-0001")   # 8 links, the most a lookup follows

    def test_loop_and_too_many_links_are_invalid_release(self):
        for c in self.each_client():
            for lookup in (c.station, c.require_station):
                with self.assertRaises(otc.InvalidReleaseError) as cm:
                    lookup("OTC-T-0911")
                self.assertIn("OTC-T-0911 -> OTC-T-0912 -> OTC-T-0911", str(cm.exception))
                with self.assertRaises(otc.InvalidReleaseError) as cm:
                    lookup("OTC-T-0930")   # 9 links
                self.assertIn("more than 8 merged_into links", str(cm.exception))

    def test_removal_without_merged_into(self):
        for c in self.each_client():
            # OTC-T-0921 has no merged_into; 0922 links to it; 0923 links to an id the release does not have
            for sid in ("OTC-T-0921", "OTC-T-0922", "OTC-T-0923"):
                self.assertIsNone(c.station(sid))
                with self.assertRaises(otc.StationRemovedError) as cm:
                    c.require_station(sid)
                self.assertEqual(cm.exception.tombstone.station_id, sid)
            self.assertIsNone(c.tombstone("OTC-T-0921").merged_into)
            with self.assertRaises(otc.StationNotFoundError):
                c.require_station("OTC-T-9999")

    def test_predictions_by_a_removed_id_use_the_survivor(self):
        at = [datetime(2099, 6, 1, tzinfo=timezone.utc)]
        for c in self.each_client():
            via = c.heights_at("OTC-T-0901", at)
            direct = c.heights_at("OTC-T-0001", at)
            self.assertEqual(via.station_id, "OTC-T-0001")
            self.assertEqual([i.height_m for i in via.items], [i.height_m for i in direct.items])
            with self.assertRaises(otc.StationRemovedError):
                c.heights_at("OTC-T-0921", at)

    def test_a_redirected_station_is_a_station_of_its_release(self):
        for c in self.each_client():
            st = c.station("OTC-T-0005")
            self.assertEqual(c.attribution([st]), c.attribution([c.station("OTC-T-0001")]))
            at = [datetime(2099, 6, 1, tzinfo=timezone.utc)]
            self.assertEqual(c.heights_at(st, at).items, c.heights_at("OTC-T-0001", at).items)


if __name__ == "__main__":
    unittest.main()
