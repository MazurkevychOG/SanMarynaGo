import { pathToFileURL } from 'node:url';

export function validateRouteCoordinates(value) {
  const points = String(value ?? '').split(';');
  if (points.length !== 2) {
    throw new Error("OSRM_TEST_COORDINATES must be 'originLon,originLat;destinationLon,destinationLat'.");
  }
  return points.map((point, index) => {
    const parts = point.split(',').map(part => part.trim());
    if (parts.length !== 2 || parts.some(part => part === '' || !Number.isFinite(Number(part)))) {
      throw new Error(`Route point ${index + 1} must contain longitude and latitude numbers.`);
    }
    const [lon, lat] = parts.map(Number);
    if (lon < -180 || lon > 180 || lat < -90 || lat > 90) {
      throw new Error(`Route point ${index + 1} is outside valid longitude/latitude ranges.`);
    }
    return [lon, lat];
  });
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  try {
    validateRouteCoordinates(process.argv[2]);
    process.stdout.write('OSRM route coordinates validated.\n');
  } catch (error) {
    process.stderr.write(error.message + '\n');
    process.exitCode = 2;
  }
}
