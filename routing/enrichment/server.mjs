import http from 'node:http';
import fs from 'node:fs';
import readline from 'node:readline';
import { pathToFileURL } from 'node:url';

const PORT = Number(process.env.PORT || 8080);
const DATA_FILE = process.env.ROAD_DATA_FILE || '/data/roads.geojsonseq';
const CELL_SIZE = 0.01;
const MAX_POINTS = 180;
const MAX_BODY_BYTES = 64 * 1024;
const EARTH_METERS_PER_DEGREE = 111320;

export function parseFeatureLine(line) {
  const value = line.trim().replace(/^\u001e/, '');
  if (!value) return null;
  const feature = JSON.parse(value);
  return feature.type === 'Feature' ? feature : null;
}
const cellKey = (lon, lat) => Math.floor(lon / CELL_SIZE) + ':' + Math.floor(lat / CELL_SIZE);
function tagsOf(feature) {
  const p = feature.properties || {};
  const tags = p.tags && typeof p.tags === 'object' ? p.tags : p;
  const rawId = String(p['@id'] ?? p.id ?? tags['@id'] ?? '').trim();
  const osmType = String(p['@type'] ?? 'way').trim().toLowerCase();
  const osmId = rawId ? (rawId.includes('/') ? rawId : osmType + '/' + rawId) : '';
  return {
    osmId,
    ...Object.fromEntries(['surface', 'smoothness', 'incline'].map(k => [k, String(tags[k] || '').trim().toLowerCase()]))
  };
}
function addSegment(index, a, b, tags) {
  if (!Array.isArray(a) || !Array.isArray(b) || a.length < 2 || b.length < 2) return;
  const [ax, ay, bx, by] = [Number(a[0]), Number(a[1]), Number(b[0]), Number(b[1])];
  if (![ax, ay, bx, by].every(Number.isFinite)) return;
  const segment = { ax, ay, bx, by, tags };
  const steps = Math.max(1, Math.ceil(Math.max(Math.abs(bx - ax), Math.abs(by - ay)) / (CELL_SIZE / 2)));
  const visited = new Set();
  for (let i = 0; i <= steps; i++) {
    const t = i / steps, key = cellKey(ax + (bx - ax) * t, ay + (by - ay) * t);
    if (visited.has(key)) continue;
    visited.add(key);
    if (!index.has(key)) index.set(key, []);
    index.get(key).push(segment);
  }
}
export function buildRoadIndex(features) {
  const index = new Map(); let segmentCount = 0;
  for (const feature of features) {
    if (!feature || feature.type !== 'Feature') continue;
    const tags = tagsOf(feature);
    const g = feature.geometry;
    const lines = g?.type === 'LineString' ? [g.coordinates] : g?.type === 'MultiLineString' ? g.coordinates : [];
    for (const line of lines) for (let i = 1; i < (line || []).length; i++) {
      addSegment(index, line[i - 1], line[i], tags); segmentCount++;
    }
  }
  return { index, segmentCount };
}
export async function loadRoadIndex(filePath) {
  const index = new Map(); let segmentCount = 0;
  const lines = readline.createInterface({ input: fs.createReadStream(filePath, { encoding: 'utf8' }), crlfDelay: Infinity });
  for await (const line of lines) {
    if (!line.trim()) continue;
    const feature = parseFeatureLine(line);
    if (!feature) continue;
    const built = buildRoadIndex([feature]);
    for (const [key, segments] of built.index) {
      if (!index.has(key)) index.set(key, []);
      index.get(key).push(...segments);
    }
    segmentCount += built.segmentCount;
  }
  return { index, segmentCount };
}
function distanceToSegment(lon, lat, s) {
  const sx = EARTH_METERS_PER_DEGREE * Math.cos(lat * Math.PI / 180), sy = EARTH_METERS_PER_DEGREE;
  const px = lon * sx, py = lat * sy, ax = s.ax * sx, ay = s.ay * sy, bx = s.bx * sx, by = s.by * sy;
  const dx = bx - ax, dy = by - ay, d2 = dx * dx + dy * dy;
  const t = d2 ? Math.max(0, Math.min(1, ((px - ax) * dx + (py - ay) * dy) / d2)) : 0;
  return Math.hypot(px - ax - t * dx, py - ay - t * dy);
}
function nearestSegment(index, lon, lat, radius) {
  const r = radius / EARTH_METERS_PER_DEGREE + CELL_SIZE;
  let best = null, bestDistance = Infinity;
  const visited = new Set();
  for (let x = Math.floor((lon - r) / CELL_SIZE); x <= Math.floor((lon + r) / CELL_SIZE); x++) {
    for (let y = Math.floor((lat - r) / CELL_SIZE); y <= Math.floor((lat + r) / CELL_SIZE); y++) {
      for (const s of index.get(x + ':' + y) || []) {
        if (visited.has(s)) continue;
        visited.add(s);
        const d = distanceToSegment(lon, lat, s);
        if (d < bestDistance) { bestDistance = d; best = s; }
      }
    }
  }
  return bestDistance <= radius ? { segment: best, distanceMeters: bestDistance } : null;
}
const haversine = (a, b) => {
  const p1 = a[1] * Math.PI / 180, p2 = b[1] * Math.PI / 180;
  const dp = p2 - p1, dl = (b[0] - a[0]) * Math.PI / 180;
  const h = Math.sin(dp / 2) ** 2 + Math.cos(p1) * Math.cos(p2) * Math.sin(dl / 2) ** 2;
  return 6371000 * 2 * Math.atan2(Math.sqrt(h), Math.sqrt(1 - h));
};
export function enrichRoute(index, coordinates, corridorMeters = 60, maxWarnings = 12) {
  if (!Array.isArray(coordinates) || coordinates.length < 2 || coordinates.length > MAX_POINTS) throw Error('coordinates must contain between 2 and 180 points');
  if (!Number.isFinite(corridorMeters) || corridorMeters < 10 || corridorMeters > 100) throw Error('corridorMeters must be between 10 and 100');
  const points = coordinates.map(p => {
    const lon = Number(p?.[0]), lat = Number(p?.[1]);
    if (!Number.isFinite(lon) || !Number.isFinite(lat) || lon < -180 || lon > 180 || lat < -90 || lat > 90) throw Error('Invalid coordinate');
    return [lon, lat];
  });
  const warnings = []; let along = 0; const active = new Map();
  for (let i = 0; i < points.length; i++) {
    if (i) along += haversine(points[i - 1], points[i]);
    const match = nearestSegment(index, points[i][0], points[i][1], corridorMeters), current = new Map();
    const s = match?.segment;
    if (s?.tags.osmId) for (const type of ['surface', 'smoothness', 'incline']) if (s.tags[type]) current.set(type + ':' + s.tags[type] + ':' + s.tags.osmId, { type, value: s.tags[type], sourceId: s.tags.osmId, matchDistanceMeters: Math.round(match.distanceMeters), fromMeters: along, toMeters: along, lastIndex: i });
    for (const [key, item] of current) {
      const previous = active.get(key);
      if (previous && i - previous.lastIndex <= 1) { previous.toMeters = along; previous.lastIndex = i; previous.matchDistanceMeters = Math.min(previous.matchDistanceMeters, item.matchDistanceMeters); }
      else { if (previous) warnings.push(previous); active.set(key, item); }
    }
    for (const [key, previous] of active) if (!current.has(key) && along - previous.toMeters > Math.max(100, corridorMeters * 2)) { warnings.push(previous); active.delete(key); }
  }
  warnings.push(...active.values());
  const seen = new Set(), unique = [];
  for (const item of warnings) {
    const key = item.type + ':' + item.value + ':' + item.sourceId + ':' + Math.round(item.fromMeters / 100);
    if (seen.has(key)) continue;
    seen.add(key);
    unique.push({ type: item.type, value: item.value, sourceId: item.sourceId, matchDistanceMeters: item.matchDistanceMeters, fromMeters: Math.round(item.fromMeters), toMeters: Math.round(item.toMeters) });
  }
  return unique.slice(0, Math.max(1, Math.min(12, Number(maxWarnings) || 12)));
}
const send = (res, status, body) => { res.writeHead(status, { 'Content-Type': 'application/json; charset=utf-8', 'Cache-Control': 'no-store' }); res.end(JSON.stringify(body)); };
export function createServer(roadIndex, options = {}) {
  const allowed = new Set((options.allowedOrigins || process.env.ALLOWED_ORIGINS || '').split(',').map(x => x.trim()).filter(Boolean));
  return http.createServer(async (req, res) => {
    const origin = req.headers.origin;
    if (origin && !allowed.has(origin)) return send(res, 403, { error: 'Origin not allowed' });
    if (origin) res.setHeader('Access-Control-Allow-Origin', origin);
    res.setHeader('Vary', 'Origin');
    res.setHeader('Access-Control-Allow-Methods', 'POST, GET, OPTIONS');
    res.setHeader('Access-Control-Allow-Headers', 'Content-Type, Accept');
    if (req.method === 'OPTIONS') { res.writeHead(204); return res.end(); }
    if (req.method === 'GET' && req.url === '/health') return send(res, 200, { status: 'ok', indexedSegments: roadIndex.segmentCount, ...(options.metadata || {}) });
    if (req.method !== 'POST' || req.url !== '/v1/enrich') return send(res, 404, { error: 'Not found' });
    let body = '', bytes = 0;
    try {
      for await (const chunk of req) {
        bytes += Buffer.byteLength(chunk);
        if (bytes > MAX_BODY_BYTES) return send(res, 413, { error: 'Request too large' });
        body += chunk;
      }
      const p = JSON.parse(body || '{}');
      return send(res, 200, { warnings: enrichRoute(roadIndex.index, p.coordinates, Number(p.corridorMeters ?? 60), p.maxWarnings ?? 12) });
    } catch (error) { return send(res, 400, { error: error.message || 'Invalid request' }); }
  });
}
async function main() {
  if (!fs.existsSync(DATA_FILE)) throw Error('Road data file not found: ' + DATA_FILE);
  const roadIndex = await loadRoadIndex(DATA_FILE);
  const manifestPath = DATA_FILE.replace(/[^/]+$/, 'manifest.json');
  let metadata = {};
  try {
    const manifest = JSON.parse(fs.readFileSync(manifestPath, 'utf8'));
    metadata = { dataset: manifest.dataset, dataBuiltAt: manifest.builtAt, sourceLastModified: manifest.sourceLastModified, sourceSha256: manifest.sourceSha256 };
  } catch (error) {
    console.warn('Road data manifest unavailable:', error.message);
  }
  createServer(roadIndex, { metadata }).listen(PORT, '0.0.0.0', () => console.log('Road enrichment listening on :' + PORT + ' with ' + roadIndex.segmentCount + ' indexed segments'));
}
if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) main().catch(e => { console.error(e); process.exit(1); });
