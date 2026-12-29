#!/usr/bin/env python3
"""Validate structural integrity of an OSM topology audit and emit review signals."""
import json
import os
import sys


def _is_int(value):
    return isinstance(value, int) and not isinstance(value, bool)


def validate(report):
    blockers = []
    advisories = []
    if not isinstance(report, dict):
        return {"schemaVersion": 1, "status": "blocked",
                "blockingIssues": ["report is not a JSON object"], "advisories": []}

    if report.get("schemaVersion") != 2:
        blockers.append("unsupported or missing audit schemaVersion (expected 2)")
    if report.get("status") != "completed":
        blockers.append("OSM topology audit did not complete")

    scope = report.get("scope")
    endpoints = report.get("endpointConnectivity")
    components = report.get("componentAnalysis")
    if not all(isinstance(section, dict) for section in (scope, endpoints, components)):
        blockers.append("required scope, endpointConnectivity or componentAnalysis section is missing or invalid")
    else:
        ways = scope.get("roadWayCount")
        nodes = scope.get("roadNodeCount")
        shared = scope.get("sharedRoadNodes")
        count = components.get("componentCount")
        if not _is_int(ways) or ways <= 0:
            blockers.append("audit contains no valid routable road-way count")
        if not _is_int(nodes) or nodes < 0:
            blockers.append("roadNodeCount is invalid")
        if not _is_int(shared) or shared < 0 or (_is_int(nodes) and shared > nodes):
            blockers.append("sharedRoadNodes is invalid")
        if components.get("status") != "completed":
            blockers.append("connected-component analysis is incomplete")
        if not _is_int(count) or count < 0 or (_is_int(ways) and count > ways):
            blockers.append("componentCount is inconsistent with roadWayCount")

        endpoint_count = endpoints.get("endpointCount")
        unshared = endpoints.get("unsharedEndpointCount")
        if not _is_int(endpoint_count) or endpoint_count < 0:
            blockers.append("endpointCount is invalid")
        if not _is_int(unshared) or unshared < 0 or (_is_int(endpoint_count) and unshared > endpoint_count):
            blockers.append("unsharedEndpointCount is invalid")

        top_components = components.get("topComponents", [])
        if not isinstance(top_components, list):
            blockers.append("topComponents must be an array")
            top_components = []
        elif any(not isinstance(item, dict) for item in top_components):
            blockers.append("topComponents contains an invalid entry")
        else:
            high = [item for item in top_components if item.get("reviewPriority") == "high"]
            if high:
                advisories.append({
                    "code": "high-priority-disconnected-components",
                    "countInTopComponents": len(high),
                    "message": "Review isolated/disconnected components containing major road classes before promoting this graph."
                })

        if not isinstance(components.get("topComponentsTruncated", False), bool):
            blockers.append("topComponentsTruncated must be a boolean")
        elif components.get("topComponentsTruncated"):
            advisories.append({
                "code": "component-list-truncated",
                "message": "Only the largest components are listed; inspect the full audit if investigating disconnected roads."
            })

        interpretation = report.get("interpretation", {})
        if not isinstance(interpretation, dict):
            blockers.append("interpretation section must be an object")
        elif interpretation.get("notProofOfCompleteness") is True:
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
    temporary = destination + ".tmp"
    try:
        with open(source, encoding="utf-8") as stream:
            report = json.load(stream)
        result = validate(report)
        with open(temporary, "w", encoding="utf-8") as stream:
            json.dump(result, stream, indent=2, sort_keys=True)
            stream.write("\\n")
        os.replace(temporary, destination)
    except Exception as exc:
        try:
            if os.path.exists(temporary):
                os.unlink(temporary)
        except OSError:
            pass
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
