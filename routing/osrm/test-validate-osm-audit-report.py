#!/usr/bin/env python3
import unittest
from validate_osm_audit_report import validate


def valid_report():
    return {
        "schemaVersion": 2,
        "status": "completed",
        "scope": {"roadWayCount": 10, "roadNodeCount": 30, "sharedRoadNodes": 20},
        "endpointConnectivity": {"endpointCount": 20, "unsharedEndpointCount": 5},
        "componentAnalysis": {
            "status": "completed", "componentCount": 2,
            "topComponents": [], "topComponentsTruncated": False
        },
        "interpretation": {"notProofOfCompleteness": True}
    }


class AuditGateTests(unittest.TestCase):
    def test_valid_report_passes_with_coverage_advisory(self):
        result = validate(valid_report())
        self.assertEqual(result["status"], "review")
        self.assertEqual(result["blockingIssues"], [])
        self.assertIn("topology-is-not-coverage-proof", [x["code"] for x in result["advisories"]])

    def test_missing_component_analysis_blocks(self):
        report = valid_report()
        report["componentAnalysis"]["status"] = "not-performed"
        result = validate(report)
        self.assertEqual(result["status"], "blocked")
        self.assertTrue(any("incomplete" in issue for issue in result["blockingIssues"]))

    def test_zero_road_ways_blocks(self):
        report = valid_report()
        report["scope"]["roadWayCount"] = 0
        result = validate(report)
        self.assertEqual(result["status"], "blocked")

    def test_high_priority_component_is_advisory_not_false_positive_block(self):
        report = valid_report()
        report["componentAnalysis"]["topComponents"] = [{"reviewPriority": "high"}]
        result = validate(report)
        self.assertEqual(result["status"], "review")
        self.assertEqual(result["blockingIssues"], [])
        self.assertIn("high-priority-disconnected-components", [x["code"] for x in result["advisories"]])

    def test_inconsistent_counts_block(self):
        report = valid_report()
        report["endpointConnectivity"]["unsharedEndpointCount"] = 25
        result = validate(report)
        self.assertEqual(result["status"], "blocked")


if __name__ == "__main__":
    unittest.main()
