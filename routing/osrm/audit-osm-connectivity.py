#!/usr/bin/env python3
"""Read-only OSM road topology audit for an .osm.pbf extract.

Connected components are computed at road-way level: two routable ways are
connected when they share at least one OSM node. SQLite keeps the analysis
disk-backed so memory use does not grow with the whole region.
"""
import json
import os
import resource
import sqlite3
import sys
import tempfile
import time
from datetime import datetime, timezone
from itertools import groupby

ROUTABLE_HIGHWAYS = {
    "motorway", "motorway_link", "trunk", "trunk_link", "primary",
    "primary_link", "secondary", "secondary_link", "tertiary",
    "tertiary_link", "unclassified", "residential", "living_street",
    "service", "road", "track",
}
TOP_COMPONENT_LIMIT = 20


class RoadAudit:
    def __init__(self, db_path):
        self.db = sqlite3.connect(db_path)
        self.db.execute("PRAGMA journal_mode=OFF")
        self.db.execute("PRAGMA synchronous=OFF")
        self.db.execute("PRAGMA temp_store=FILE")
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

    def _find_component_root(self, way_id):
        db = self.db
        path = []
        current = way_id
        while True:
            row = db.execute(
                "SELECT parent_id FROM component_parent WHERE way_id=?", (current,)
            ).fetchone()
            if row is None:
                raise RuntimeError("Missing component parent for road way " + current)
            parent = row[0]
            if parent == current:
                root = current
                break
            path.append(current)
            current = parent
        if path:
            db.executemany(
                "UPDATE component_parent SET parent_id=? WHERE way_id=?",
                ((root, item) for item in path)
            )
        return root

    def _union_components(self, left, right):
        left_root = self._find_component_root(left)
        right_root = self._find_component_root(right)
        if left_root == right_root:
            return
        left_size = self.db.execute(
            "SELECT component_size FROM component_parent WHERE way_id=?", (left_root,)
        ).fetchone()[0]
        right_size = self.db.execute(
            "SELECT component_size FROM component_parent WHERE way_id=?", (right_root,)
        ).fetchone()[0]
        # Union by size bounds tree depth; the reported representative is
        # calculated independently as MIN(way_id), so root choice is internal.
        if left_size < right_size:
            parent, child = right_root, left_root
            parent_size = right_size
        else:
            parent, child = left_root, right_root
            parent_size = left_size
        self.db.execute(
            "UPDATE component_parent SET parent_id=? WHERE way_id=?",
            (parent, child)
        )
        self.db.execute(
            "UPDATE component_parent SET component_size=? WHERE way_id=?",
            (parent_size + (left_size if child == left_root else right_size), parent)
        )

    def _component_report(self):
        db = self.db
        db.execute("DROP TABLE IF EXISTS component_parent")
        db.execute("""CREATE TABLE component_parent(
            way_id TEXT PRIMARY KEY, parent_id TEXT NOT NULL, component_size INTEGER NOT NULL)""")
        db.execute("INSERT INTO component_parent SELECT id,id,1 FROM ways")
        db.commit()

        # Stream node incidence from disk; each shared node unions all ways
        # that touch it. No in-memory adjacency graph is constructed.
        cursor = db.execute("""
            SELECT node_id, way_id FROM way_nodes
            ORDER BY node_id, way_id
        """)
        for node_id, rows in groupby(cursor, key=lambda row: row[0]):
            row_iter = iter(rows)
            first = next(row_iter, None)
            if first is None:
                continue
            anchor = first[1]
            for row in row_iter:
                self._union_components(anchor, row[1])
        db.commit()

        db.execute("DROP TABLE IF EXISTS component_members")
        db.execute("""CREATE TABLE component_members(
            way_id TEXT PRIMARY KEY, root_id TEXT NOT NULL)""")
        db.execute("CREATE INDEX component_members_by_root ON component_members(root_id)")
        batch = []
        for (way_id,) in db.execute("SELECT id FROM ways ORDER BY id"):
            batch.append((way_id, self._find_component_root(way_id)))
            if len(batch) >= 5000:
                db.executemany("INSERT INTO component_members VALUES(?,?)", batch)
                batch.clear()
        if batch:
            db.executemany("INSERT INTO component_members VALUES(?,?)", batch)
        db.commit()

        db.execute("DROP TABLE IF EXISTS component_stats")
        db.execute("""
            CREATE TABLE component_stats AS
            SELECT m.root_id, COUNT(DISTINCT m.way_id) AS way_count,
                   COUNT(DISTINCT n.node_id) AS node_count
            FROM component_members m
            JOIN way_nodes n ON n.way_id=m.way_id
            GROUP BY m.root_id
        """)
        component_count = db.execute("SELECT COUNT(*) FROM component_stats").fetchone()[0]
        singleton_count = db.execute(
            "SELECT COUNT(*) FROM component_stats WHERE way_count=1"
        ).fetchone()[0]
        small_count = db.execute(
            "SELECT COUNT(*) FROM component_stats WHERE way_count<=5"
        ).fetchone()[0]
        largest = db.execute("""
            SELECT root_id,way_count,node_count FROM component_stats
            ORDER BY way_count DESC, root_id LIMIT 1
        """).fetchone()
        largest_ways = largest[1] if largest else 0
        largest_representative = None
        if largest:
            largest_representative = db.execute(
                "SELECT MIN(way_id) FROM component_members WHERE root_id=?", (largest[0],)
            ).fetchone()[0]
        largest_classes = []
        if largest:
            largest_classes = [
                {"highway": row[0], "wayCount": row[1]}
                for row in db.execute("""
                    SELECT w.highway,COUNT(*) FROM component_members m
                    JOIN ways w ON w.id=m.way_id
                    WHERE m.root_id=? GROUP BY w.highway ORDER BY w.highway
                """, (largest[0],))
            ]

        top = []
        rows = db.execute("""
            SELECT MIN(m.way_id),s.way_count,s.node_count
            FROM component_stats s JOIN component_members m ON m.root_id=s.root_id
            GROUP BY s.root_id,s.way_count,s.node_count
            ORDER BY s.way_count DESC, MIN(m.way_id) LIMIT ?
        """, (TOP_COMPONENT_LIMIT,)).fetchall()
        for root_id, way_count, node_count in rows:
            # root_id in component_stats is the internal union-find root.
            component_root = db.execute(
                "SELECT root_id FROM component_members WHERE way_id=?", (root_id,)
            ).fetchone()[0]
            classes = [
                {"highway": row[0], "wayCount": row[1]}
                for row in db.execute("""
                    SELECT w.highway,COUNT(*) FROM component_members m
                    JOIN ways w ON w.id=m.way_id
                    WHERE m.root_id=? GROUP BY w.highway ORDER BY w.highway
                """, (component_root,))
            ]
            isolated_count = db.execute("""
                SELECT COUNT(*) FROM (
                    SELECT e.way_id
                    FROM endpoints e JOIN way_nodes n ON n.node_id=e.node_id
                    JOIN component_members m ON m.way_id=e.way_id
                    WHERE m.root_id=?
                    GROUP BY e.way_id
                    HAVING SUM(CASE WHEN (
                        SELECT COUNT(*) FROM way_nodes incidence
                        WHERE incidence.node_id=e.node_id
                    )=1 THEN 1 ELSE 0 END)=2
                )
            """, (component_root,)).fetchone()[0]
            major_count = sum(
                item["wayCount"] for item in classes
                if item["highway"] in {"motorway", "motorway_link", "trunk",
                                       "trunk_link", "primary", "primary_link",
                                       "secondary", "secondary_link"}
            )
            notable_count = major_count + sum(
                item["wayCount"] for item in classes
                if item["highway"] in {"tertiary", "tertiary_link"}
            )
            if way_count <= 2 and major_count and isolated_count:
                priority = "high"
                reasons = ["small component contains a major road class",
                           "at least one way has two unshared endpoints"]
            elif way_count <= 5 and (major_count or notable_count or way_count == 1):
                priority = "medium"
                reasons = ["small component contains a major/tertiary road or is a singleton"]
            else:
                priority = "low"
                reasons = ["no strong small-component road-class/endpoint combination"]
            top.append({
                "representativeWayId": root_id,
                "wayCount": way_count,
                "nodeCount": node_count,
                "byHighwayClass": classes,
                "reviewPriority": priority,
                "reviewSignals": reasons,
                "waysWithBothEndpointsUnshared": isolated_count
            })

        return {
            "status": "completed",
            "method": "disk-backed union-find over shared OSM nodes; vertices are routable ways",
            "componentCount": component_count,
            "largestComponent": ({
                "representativeWayId": largest_representative,
                "wayCount": largest[1],
                "nodeCount": largest[2],
                "shareOfRoadWaysPercent": round(largest_ways * 100 / self.ways, 2) if self.ways else 0,
                "byHighwayClass": largest_classes
            } if largest else None),
            "singletonComponentCount": singleton_count,
            "smallComponentsUpToFiveWays": small_count,
            "topComponents": top,
            "topComponentsTruncated": component_count > len(top),
            "topComponentsReviewPriorityCounts": {
                level: sum(1 for item in top if item["reviewPriority"] == level)
                for level in ("high", "medium", "low")
            },
            "reviewScoring": {
                "status": "advisory-heuristic",
                "scope": "topComponents only",
                "high": "At most two ways, a motorway/trunk/primary/secondary class, and at least one way with both endpoints unshared.",
                "medium": "At most five ways and a major/tertiary class, or a singleton component.",
                "low": "No stronger combination of size, road class and endpoint signals.",
                "warning": "Priority is not a defect verdict. Extract boundaries, islands, ramps, access restrictions and legitimate disconnected roads can trigger signals."
            },
            "interpretation": "Small or disconnected components are review signals, not automatic defects. Islands, private roads, tracks, ferries, bridges, tunnels, access restrictions and extract boundaries can create legitimate separate components."
        }

    def report(self, source):
        self.db.commit()
        db = self.db
        road_nodes = db.execute("SELECT COUNT(DISTINCT node_id) FROM way_nodes").fetchone()[0]
        shared_nodes = db.execute("""
            SELECT COUNT(*) FROM (
              SELECT node_id FROM way_nodes GROUP BY node_id HAVING COUNT(*) > 1
            )
        """).fetchone()[0]
        endpoint_total = db.execute("""
            SELECT COUNT(*) FROM (SELECT DISTINCT way_id,node_id FROM endpoints)
        """).fetchone()[0]
        unshared_count = db.execute("""
            WITH distinct_endpoints AS (
                SELECT DISTINCT way_id,node_id FROM endpoints
            )
            SELECT COUNT(*) FROM distinct_endpoints e
            WHERE (SELECT COUNT(*) FROM way_nodes n WHERE n.node_id=e.node_id)=1
        """).fetchone()[0]
        ways_with_unshared = db.execute("""
            WITH distinct_endpoints AS (
                SELECT DISTINCT way_id,node_id FROM endpoints
            )
            SELECT COUNT(*) FROM (
                SELECT e.way_id FROM distinct_endpoints e
                WHERE (SELECT COUNT(*) FROM way_nodes n WHERE n.node_id=e.node_id)=1
                GROUP BY e.way_id
            )
        """).fetchone()[0]
        both_unshared_count = db.execute("""
            WITH distinct_endpoints AS (
                SELECT DISTINCT way_id,node_id FROM endpoints
            )
            SELECT COUNT(*) FROM (
                SELECT e.way_id FROM distinct_endpoints e
                WHERE (SELECT COUNT(*) FROM way_nodes n WHERE n.node_id=e.node_id)=1
                GROUP BY e.way_id HAVING COUNT(*)>=2
            )
        """).fetchone()[0]
        both_unshared_examples = [
            row[0] for row in db.execute("""
                WITH distinct_endpoints AS (
                    SELECT DISTINCT way_id,node_id FROM endpoints
                )
                SELECT e.way_id FROM distinct_endpoints e
                WHERE (SELECT COUNT(*) FROM way_nodes n WHERE n.node_id=e.node_id)=1
                GROUP BY e.way_id HAVING COUNT(*)>=2
                ORDER BY e.way_id LIMIT 100
            """)
        ]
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
        for way_id in both_unshared_examples:
            row = db.execute("SELECT highway,node_count FROM ways WHERE id=?", (way_id,)).fetchone()
            examples.append({"wayId": way_id, "highway": row[0], "nodeCount": row[1]})
        components = self._component_report()
        return {
            "schemaVersion": 2,
            "status": "completed",
            "checkedAt": datetime.now(timezone.utc).isoformat(),
            "sourceFile": os.path.basename(source),
            "method": "shared OSM node and road-way endpoint audit with full road-way connected-component analysis",
            "scope": {
                "routableHighwayClasses": sorted(ROUTABLE_HIGHWAYS),
                "roadWayCount": self.ways,
                "roadNodeCount": road_nodes,
                "sharedRoadNodes": shared_nodes,
                "sharedRoadNodePercent": round(shared_nodes * 100 / road_nodes, 2) if road_nodes else 0
            },
            "endpointConnectivity": {
                "endpointCount": endpoint_total,
                "unsharedEndpointCount": unshared_count,
                "unsharedEndpointPercent": round(unshared_count * 100 / endpoint_total, 2) if endpoint_total else 0,
                "waysWithAtLeastOneUnsharedEndpoint": ways_with_unshared,
                "waysWithBothEndpointsUnshared": both_unshared_count,
                "isolatedWayCandidates": examples,
                "examplesTruncated": both_unshared_count > len(examples),
                "byHighwayClass": [
                    {"highway": row[0], "wayCount": row[1], "waysWithUnsharedEndpoints": row[2]}
                    for row in class_rows
                ]
            },
            "componentAnalysis": components,
            "interpretation": {
                "warning": "Endpoint anomalies and disconnected components are review signals, not automatic defects. Legitimate dead ends, private roads, service roads, ferries, bridges, tunnels, islands and dataset boundaries can produce these patterns.",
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
            parse_started = time.perf_counter()
            Handler().apply_file(source, locations=False)
            parse_seconds = time.perf_counter() - parse_started
            analysis_started = time.perf_counter()
            report = audit.report(source)
            analysis_seconds = time.perf_counter() - analysis_started
            audit.db.commit()
            report["performance"] = {
                "inputPbfBytes": os.path.getsize(source),
                "sqliteDatabaseBytes": os.path.getsize(os.path.join(temp, "audit.sqlite")),
                "pbfReadAndIndexSeconds": round(parse_seconds, 3),
                "topologyAnalysisSeconds": round(analysis_seconds, 3),
                "totalSeconds": round(parse_seconds + analysis_seconds, 3),
                "peakProcessRssBytes": resource.getrusage(resource.RUSAGE_SELF).ru_maxrss * 1024,
                "measurementNote": "Peak RSS is process-wide and may include earlier work in this process; timings are one-run observations, not performance guarantees."
            }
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
    components = report["componentAnalysis"]
    print("OSM topology audit complete: %s road ways; %s unshared endpoints; %s connected components." %
          (report["scope"]["roadWayCount"], stats["unsharedEndpointCount"], components["componentCount"]))
    print("Report: " + output)
    return 0


if __name__ == "__main__":
    sys.exit(main())
