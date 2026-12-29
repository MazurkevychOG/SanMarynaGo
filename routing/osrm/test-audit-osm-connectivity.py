import importlib.util
import os
import tempfile
import unittest

SCRIPT = os.path.join(os.path.dirname(__file__), "audit-osm-connectivity.py")
SPEC = importlib.util.spec_from_file_location("osm_audit", SCRIPT)
MODULE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(MODULE)


class RoadAuditTests(unittest.TestCase):
    def make_audit(self, temp):
        return MODULE.RoadAudit(os.path.join(temp, "test.sqlite"))

    def test_shared_junction_and_isolated_way_candidate(self):
        with tempfile.TemporaryDirectory() as temp:
            audit = self.make_audit(temp)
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
                components = report["componentAnalysis"]
                self.assertEqual(components["status"], "completed")
                self.assertEqual(components["componentCount"], 2)
                self.assertEqual(components["largestComponent"]["wayCount"], 2)
                self.assertEqual(components["singletonComponentCount"], 1)
                self.assertEqual(components["smallComponentsUpToFiveWays"], 2)
                self.assertTrue(report["interpretation"]["notProofOfCompleteness"])
            finally:
                audit.close()

    def test_transitive_chain_forms_one_component(self):
        with tempfile.TemporaryDirectory() as temp:
            audit = self.make_audit(temp)
            try:
                audit.add_way(101, "primary", [1, 2, 3])
                audit.add_way(102, "secondary", [3, 4, 5])
                audit.add_way(103, "tertiary", [5, 6, 7])
                components = audit.report("sample.osm.pbf")["componentAnalysis"]
                self.assertEqual(components["componentCount"], 1)
                self.assertEqual(components["largestComponent"]["wayCount"], 3)
                self.assertEqual(components["largestComponent"]["nodeCount"], 7)
                self.assertEqual(components["largestComponent"]["shareOfRoadWaysPercent"], 100.0)
            finally:
                audit.close()

    def test_large_transitive_chain_and_high_degree_junction(self):
        with tempfile.TemporaryDirectory() as temp:
            audit = self.make_audit(temp)
            try:
                # A long chain exercises union-by-size and path compression.
                for index in range(1200):
                    audit.add_way(10000 + index, "residential",
                                  [index + 1, index + 2, index + 3])
                # Many ways sharing one node exercise streaming incidence groups.
                for index in range(300):
                    audit.add_way(30000 + index, "service",
                                  [50000 + index, 999999, 60000 + index])
                components = audit.report("synthetic-large.osm.pbf")["componentAnalysis"]
                self.assertEqual(components["componentCount"], 2)
                self.assertEqual(components["largestComponent"]["wayCount"], 1200)
                self.assertEqual(components["topComponents"][0]["reviewPriority"], "low")
            finally:
                audit.close()

    def test_major_isolated_component_gets_advisory_review_signal(self):
        with tempfile.TemporaryDirectory() as temp:
            audit = self.make_audit(temp)
            try:
                audit.add_way(1, "primary", [10, 11, 12])
                audit.add_way(2, "residential", [12, 13, 14])
                audit.add_way(3, "trunk", [20, 21, 22])
                components = audit.report("sample.osm.pbf")["componentAnalysis"]
                isolated = next(item for item in components["topComponents"]
                                if item["representativeWayId"] == "3")
                self.assertEqual(isolated["reviewPriority"], "high")
                self.assertIn("advisory-heuristic", components["reviewScoring"]["status"])
            finally:
                audit.close()

    def test_legitimate_shared_endpoint_is_not_isolated(self):
        with tempfile.TemporaryDirectory() as temp:
            audit = self.make_audit(temp)
            try:
                audit.add_way(1, "primary", [1, 2, 3])
                audit.add_way(2, "secondary", [3, 4, 5])
                stats = audit.report("sample.osm.pbf")["endpointConnectivity"]
                self.assertEqual(stats["waysWithBothEndpointsUnshared"], 0)
            finally:
                audit.close()

    def test_closed_way_endpoint_is_counted_once(self):
        with tempfile.TemporaryDirectory() as temp:
            audit = self.make_audit(temp)
            try:
                audit.add_way(9, "residential", [1, 2, 1])
                endpoints = audit.report("closed-way.osm.pbf")["endpointConnectivity"]
                self.assertEqual(endpoints["endpointCount"], 1)
                self.assertEqual(endpoints["unsharedEndpointCount"], 1)
                self.assertEqual(endpoints["waysWithBothEndpointsUnshared"], 0)
            finally:
                audit.close()

    def test_ignores_non_routable_and_short_ways(self):
        with tempfile.TemporaryDirectory() as temp:
            audit = self.make_audit(temp)
            try:
                audit.add_way(1, "footway", [1, 2, 3])
                audit.add_way(2, "primary", [4])
                report = audit.report("sample.osm.pbf")
                self.assertEqual(report["scope"]["roadWayCount"], 0)
                self.assertEqual(report["componentAnalysis"]["componentCount"], 0)
                self.assertIsNone(report["componentAnalysis"]["largestComponent"])
            finally:
                audit.close()


if __name__ == "__main__":
    unittest.main()
