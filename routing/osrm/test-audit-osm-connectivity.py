import importlib.util
import os
import tempfile
import unittest

SCRIPT = os.path.join(os.path.dirname(__file__), "audit-osm-connectivity.py")
SPEC = importlib.util.spec_from_file_location("osm_audit", SCRIPT)
MODULE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(MODULE)


class RoadAuditTests(unittest.TestCase):
    def test_shared_junction_and_isolated_way_candidate(self):
        with tempfile.TemporaryDirectory() as temp:
            audit = MODULE.RoadAudit(os.path.join(temp, "test.sqlite"))
            try:
                audit.add_way(1, "primary", [10, 11, 12])
                audit.add_way(2, "residential", [12, 13, 14])
                audit.add_way(3, "track", [20, 21, 22])
                audit.add_way(4, "footway", [30, 31])
                report = audit.report("sample.osm.pbf")
                self.assertEqual(report["scope"]["roadWayCount"], 3)
                self.assertEqual(report["scope"]["sharedRoadNodes"], 1)
                stats = report["endpointConnectivity"]
                self.assertEqual(stats["waysWithBothEndpointsUnshared"], 1)
                self.assertEqual(stats["isolatedWayCandidates"][0]["wayId"], "3")
                self.assertEqual(report["componentAnalysis"]["status"], "not-performed")
                self.assertTrue(report["interpretation"]["notProofOfCompleteness"])
            finally:
                audit.close()

    def test_legitimate_shared_endpoint_is_not_isolated(self):
        with tempfile.TemporaryDirectory() as temp:
            audit = MODULE.RoadAudit(os.path.join(temp, "test.sqlite"))
            try:
                audit.add_way(1, "primary", [1, 2, 3])
                audit.add_way(2, "secondary", [3, 4, 5])
                stats = audit.report("sample.osm.pbf")["endpointConnectivity"]
                self.assertEqual(stats["waysWithBothEndpointsUnshared"], 0)
            finally:
                audit.close()

    def test_ignores_non_routable_and_short_ways(self):
        with tempfile.TemporaryDirectory() as temp:
            audit = MODULE.RoadAudit(os.path.join(temp, "test.sqlite"))
            try:
                audit.add_way(1, "footway", [1, 2, 3])
                audit.add_way(2, "primary", [4])
                self.assertEqual(audit.report("sample.osm.pbf")["scope"]["roadWayCount"], 0)
            finally:
                audit.close()


if __name__ == "__main__":
    unittest.main()
