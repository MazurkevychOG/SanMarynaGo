#!/usr/bin/env python3
"""Integration test for the OSM audit -> quality report -> manifest -> deploy gate pipeline."""
import json
import os
import subprocess
import tempfile
import unittest

ROOT = os.path.dirname(os.path.abspath(__file__))
VALIDATOR = os.path.join(ROOT, "validate-osm-audit-report.py")
DEPLOY_GATE = os.path.join(ROOT, "require-osm-audit-quality.sh")


def valid_audit_report():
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


class OSMAuditPipelineTests(unittest.TestCase):
    def run_pipeline(self, report):
        with tempfile.TemporaryDirectory() as directory:
            report_path = os.path.join(directory, "osm-connectivity-report.json")
            quality_path = os.path.join(directory, "osm-audit-quality.json")
            manifest_path = os.path.join(directory, "manifest.json")
            with open(report_path, "w", encoding="utf-8") as stream:
                json.dump(report, stream)

            validation = subprocess.run(
                ["python3", VALIDATOR, report_path, quality_path],
                text=True, capture_output=True, check=False
            )
            with open(quality_path, encoding="utf-8") as stream:
                quality = json.load(stream)

            # Match build-region.sh's jq --slurpfile manifest embedding:
            # the generated quality document is stored as manifest.osmAuditQuality.
            embedding = subprocess.run(
                ["jq", "-n", "--slurpfile", "quality", quality_path,
                 "{osmAuditQuality:$quality[0]}"],
                text=True, capture_output=True, check=True
            )
            with open(manifest_path, "w", encoding="utf-8") as stream:
                stream.write(embedding.stdout)

            deployment = subprocess.run(
                ["bash", DEPLOY_GATE, manifest_path],
                text=True, capture_output=True, check=False
            )
            return validation.returncode, quality, deployment.returncode

    def test_completed_audit_flows_through_manifest_and_review_is_deployable(self):
        validation_code, quality, deploy_code = self.run_pipeline(valid_audit_report())
        self.assertEqual(validation_code, 0)
        self.assertEqual(quality["status"], "review")
        self.assertEqual(quality["blockingIssues"], [])
        self.assertEqual(deploy_code, 0)

    def test_clean_audit_flows_through_manifest_as_passed(self):
        report = valid_audit_report()
        report["interpretation"] = {}
        validation_code, quality, deploy_code = self.run_pipeline(report)
        self.assertEqual(validation_code, 0)
        self.assertEqual(quality["status"], "passed")
        self.assertEqual(deploy_code, 0)

    def test_structurally_invalid_audit_is_blocked_at_deploy_gate(self):
        report = valid_audit_report()
        report["componentAnalysis"]["status"] = "incomplete"
        validation_code, quality, deploy_code = self.run_pipeline(report)
        self.assertNotEqual(validation_code, 0)
        self.assertEqual(quality["status"], "blocked")
        self.assertNotEqual(deploy_code, 0)

    def test_impossible_counters_are_blocked_at_deploy_gate(self):
        report = valid_audit_report()
        report["endpointConnectivity"]["unsharedEndpointCount"] = 99
        validation_code, quality, deploy_code = self.run_pipeline(report)
        self.assertNotEqual(validation_code, 0)
        self.assertEqual(quality["status"], "blocked")
        self.assertNotEqual(deploy_code, 0)


if __name__ == "__main__":
    unittest.main()
