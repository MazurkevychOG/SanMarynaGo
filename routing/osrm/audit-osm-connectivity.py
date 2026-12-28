#!/usr/bin/env python3
"""Read-only OSM road-endpoint connectivity audit for an .osm.pbf extract.

This reports topology signals, not definitive road defects: unshared endpoints
can be legitimate cul-de-sacs, private roads, ferry links or mapping boundaries.
"""
import json
import os
import sqlite3
import sys
import tempfile
from collections import Counter
from datetime import datetime, timezone

ROUTABLE_HIGHWAYS = {
    "motorway", "motorway_link", "trunk", "trunk_link", "primary",
    "primary_link", "secondary", "secondary_link", "tertiary",
    "tertiary_link", "unclassified", "residential", "living_street",
    "service", "road", "track",
}


class RoadAudit:
    def __init__(self, db_path):
        self.db = sqlite3.connect(db_path)
        self.db.execute("PRAGMA journal_mode=OFF")
        self.db.execute("PRAGMA synchronous=OFF")
        self.db.executescript("""
            CREATE TABLE ways(id TEXT PRIMARY KEY, highway TEXT, node_count INTEGER);
            CREATE TABLE way_nodes(node_id TEXT, way_id TEXT,
                PRIMARY KEY(node_id, way_id));
            CREATE INDEX way_nodes_by_node ON way_nodes(node_id);
            CREATE TABLE endpoints(way_id TEXT, node_id TEXT, side TEXT,
                PRIMARY KEY(way_id, side));
            CREATE INDEX endpoints_by_node ON endpoints(node_id);
        """)
        self.ways = 0

    def add_way(self, way_id, highway, node_ids):
        if highway not in ROUTABLE_HIGHWAYS:
            return
        nodes = [str(node) for node in node_ids]
        if len(nodes) < 2:
            return
        wid = str(way_id)
        self.db.execute("INSERT INTO ways VALUES(?,?,?)", (wid, highway, len(nodes)))
        self.db.executemany("INSERT OR IGNORE INTO way_nodes VALUES(?,?)",
                            ((node, wid) for node in set(nodes)))
        self.db.execute("INSERT INTO endpoints VALUES(?,?,?)", (wid, nodes[0], "start"))
        self.db.execute("INSERT INTO endpoints VALUES(?,?,?)", (wid, nodes[-1], "end"))
        self.ways += 1
        if self.ways % 5000 == 0:
            self.db.commit()

    def report(self, source):
        self.db.commit()
        db = self.db
        road_nodes = db.execute("SELECT COUNT(DISTINCT node_id) FROM way_nodes").fetchone()[0]
        shared_nodes = db.execute("""
            SELECT COUNT(*) FROM (
              SELECT node_id FROM way_nodes GROUP BY node_id HAVING COUNT(*) > 1
            )
        """).fetchone()[0]
        endpoint_rows = db.execute("""
            SELECT e.way_id,e.node_id,COUNT(n.way_id) AS degree
            FROM endpoints e JOIN way_nodes n ON n.node_id=e.node_id
            GROUP BY e.way_id,e.node_id
        """).fetchall()
        # Count unique way endpoints; a closed way may share the same first/last node.
        endpoint_total = len(endpoint_rows)
        unshared = [(way_id, node_id) for way_id, node_id, degree in endpoint_rows if degree == 1]
        by_way = Counter(way_id for way_id, _ in unshared)
        both_unshared = [way_id for way_id, count in by_way.items() if count >= 2]
        class_rows = db.execute("""
            SELECT w.highway,COUNT(DISTINCT w.id),
              COUNT(DISTINCT CASE WHEN e.degree=1 THEN w.id END)
            FROM ways w
            LEFT JOIN (
              SELECT e.way_id,e.node_id,COUNT(n.way_id) AS degree
              FROM endpoints e JOIN way_nodes n ON n.node_id=e.node_id
              GROUP BY e.way_id,e.node_id
            ) e ON e.way_id=w.id
            GROUP BY w.highway ORDER BY w.highway
        """).fetchall()
        examples = []
        for way_id in both_unshared[:100]:
            row = db.execute("SELECT highway,node_count FROM ways WHERE id=?", (way_id,)).fetchone()
            examples.append({"wayId": way_id, "highway": row[0], "nodeCount": row[1]})
        return {
            "schemaVersion": 1,
            "status": "completed",
            "checkedAt": datetime.now(timezone.utc).isoformat(),
            "sourceFile": os.path.basename(source),
            "method": "shared OSM node and road-way endpoint audit",
            "scope": {
                "routableHighwayClasses": sorted(ROUTABLE_HIGHWAYS),
                "roadWayCount": self.ways,
                "roadNodeCount": road_nodes,
                "sharedRoadNodes": shared_nodes,
                "sharedRoadNodePercent": round(shared_nodes * 100 / road_nodes, 2) if road_nodes else 0
            },
            "endpointConnectivity": {
                "endpointCount": endpoint_total,
                "unsharedEndpointCount": len(unshared),
                "unsharedEndpointPercent": round(len(unshared) * 100 / endpoint_total, 2) if endpoint_total else 0,
                "waysWithAtLeastOneUnsharedEndpoint": len(by_way),
                "waysWithBothEndpointsUnshared": len(both_unshared),
                "isolatedWayCandidates": examples,
                "examplesTruncated": len(both_unshared) > len(examples),
                "byHighwayClass": [
                    {"highway": row[0], "wayCount": row[1], "waysWithUnsharedEndpoints": row[2]}
                    for row in class_rows
                ]
            },
            "componentAnalysis": {
                "status": "not-performed",
                "reason": "This lightweight audit checks shared-node connectivity and endpoint anomalies; it does not claim a complete connected-component decomposition."
            },
            "interpretation": {
                "warning": "Unshared endpoints and isolated-way candidates are review signals, not automatic defects. Legitimate dead ends, private roads, service roads, ferries, bridges, tunnels and dataset boundaries can produce these patterns.",
                "notProofOfCompleteness": True
            }
        }

    def close(self):
        self.db.close()


def audit_pbf(source, output):
    try:
        import osmium
    except ImportError as exc:
        raise RuntimeError("python3-osmium is required; install it with the routing host bootstrap.") from exc
    with tempfile.TemporaryDirectory(prefix="sanmarynago-osm-audit-") as temp:
        audit = RoadAudit(os.path.join(temp, "audit.sqlite"))
        class Handler(osmium.SimpleHandler):
            def way(self, way):
                highway = way.tags.get("highway")
                if highway in ROUTABLE_HIGHWAYS:
                    audit.add_way(way.id, highway, (node.ref for node in way.nodes))
        try:
            Handler().apply_file(source, locations=False)
            report = audit.report(source)
        finally:
            audit.close()
    temp_output = output + ".tmp"
    with open(temp_output, "w", encoding="utf-8") as stream:
        json.dump(report, stream, indent=2, sort_keys=True)
        stream.write("\n")
    os.replace(temp_output, output)
    return report


def main():
    if len(sys.argv) != 3:
        print("Usage: audit-osm-connectivity.py INPUT.osm.pbf OUTPUT.json", file=sys.stderr)
        return 2
    source, output = sys.argv[1:]
    if not os.path.isfile(source) or os.path.islink(source):
        print("Input PBF must be an existing regular file, not a symlink.", file=sys.stderr)
        return 2
    try:
        report = audit_pbf(source, output)
    except Exception as exc:
        print("OSM connectivity audit failed: " + str(exc), file=sys.stderr)
        return 1
    stats = report["endpointConnectivity"]
    print("OSM topology audit complete: %s road ways; %s unshared endpoints; %s isolated-way candidates." %
          (report["scope"]["roadWayCount"], stats["unsharedEndpointCount"], stats["waysWithBothEndpointsUnshared"]))
    print("Report: " + output)
    return 0


if __name__ == "__main__":
    sys.exit(main())
