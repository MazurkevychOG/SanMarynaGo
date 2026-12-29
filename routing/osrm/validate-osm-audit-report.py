#!/usr/bin/env python3
"""Validate structural integrity of an OSM topology audit and emit review signals."""
import json
import os
import sys


def validate(report):
    blockers = []
    advisories = []
    if not isinstance(report, dict):
        return {"status": "blocked", "blockingIssues": ["report is not a JSON object"], "advisories": []}
    if report.get("schemaVersion") != 2:
        blockers.append("unsupported or missing audit schemaVersion (expected 2)")
    if report.get("status") != "completed":
        blockers.append("OSM topology audit did not complete")
    scope = report.get("scope")
    endpoints = report.get("endpointConnectivity")
    components = report.get("componentAnalysis")
    if not isinstance(scope, dict) or not isinstance(endpoints, dict) or not isinstance(components, dict):
        blockers.append("required scope, endpointConnectivity or componentAnalysis section is missing")
    else:
        ways = scope.get("roadWayCount")
        nodes = scope.get("roadNodeCount")
        count = components.get("componentCount")
        if not isinstance(ways, int) or ways <= 0:
            blockers.append("audit contains no routable road ways")
        if not isinstance(nodes, int) or nodes < 0:
            blockers.append("roadNodeCount is invalid")
        if components.get("status") != "completed":
            blockers.append("connected-component analysis is incomplete")
        if not isinstance(count, int) or count < 0 or (isinstance(ways, int) and count > ways):
            blockers.append("componentCount is inconsistent with roadWayCount")
        shared = scope.get("sharedRoadNodes")
        if not isinstance(shared, int) or shared < 0 or (isinstance(nodes, int) and shared > nodes):
            blockers.append("sharedRoadNodes is invalid")
        endpoint_count = endpoints.get("endpointCount")
        unshared = endpoints.get("unsharedEndpointCount")
        if not isinstance(endpoint_count, int) or endpoint_count < 0:
            blockers.append("endpointCount is invalid")
        if not isinstance(unshared, int) or unshared < 0 or (isinstance(endpoint_count, int) and unshared > endpoint_count):
            blockers.append("unsharedEndpointCount is invalid")
        high = [
            item for item in components.get("topComponents", [])
            if isinstance(item, dict) and item.get("reviewPriority") == "high"
        ] if isinstance(components.get("topComponents", []), list) else []
        if high:
            advisories.append({
                "code": "high-priority-disconnected-components",
                "countInTopComponents": len(high),
                "message": "Review isolated/disconnected components containing major road classes before promoting this graph."
            })
        if components.get("topComponentsTruncated"):
            advisories.append({
                "code": "component-list-truncated",
                "message": "Only the largest components are listed; inspect the full audit if investigating disconnected roads."
            })
        if report.get("interpretation", {}).get("notProofOfCompleteness") is True:
            advisories.append({
                "code": "topology-is-not-coverage-proof",
                "message": "Topology audit does not replace representative route coverage and regression tests."
            })
    return {
        "schemaVersion": 1,
        "status": "blocked" if blockers else ("review" if advisories else "passed"),
        "blockingIssues": blockers,
        "advisories": advisories,
        "policy": "Structural integrity is blocking; topology anomalies are advisory because legitimate isolated roads, islands and extract boundaries exist."
    }


def main():
    if len(sys.argv) != 3:
        print("Usage: validate-osm-audit-report.py INPUT.json OUTPUT.json", file=sys.stderr)
        return 2
    source, destination = sys.argv[1:]
    if not os.path.isfile(source) or os.path.islink(source):
        print("Audit report must be an existing regular file, not a symlink.", file=sys.stderr)
        return 2
    try:
        with open(source, encoding="utf-8") as stream:
            report = json.load(stream)
        result = validate(report)
        temporary = destination + ".tmp"
        with open(temporary, "w", encoding="utf-8") as stream:
            json.dump(result, stream, indent=2, sort_keys=True)
            stream.write("\\n")
        os.replace(temporary, destination)
    except Exception as exc:
        print("OSM audit validation failed: " + str(exc), file=sys.stderr)
        return 1
    print("OSM audit quality gate: " + result["status"])
    for issue in result["blockingIssues"]:
        print("BLOCK: " + issue, file=sys.stderr)
    for item in result["advisories"]:
        print("REVIEW: " + item["code"] + " — " + item["message"])
    return 1 if result["status"] == "blocked" else 0


if __name__ == "__main__":
    sys.exit(main())
