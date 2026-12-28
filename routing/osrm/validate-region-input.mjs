import { pathToFileURL } from 'node:url';

export function validateRegionInputs({ bounds, health, origin, destination }) {
  const parseNumbers = (value, count, name) => {
    const parts = String(value ?? '').split(',').map(part => part.trim());
    if (parts.length !== count || parts.some(part => part === '' || !Number.isFinite(Number(part)))) {
      throw new Error(`${name} must contain ${count} comma-separated numbers.`);
    }
    return parts.map(Number);
  };

  const [west, south, east, north] = parseNumbers(bounds, 4, 'BOUNDS');
  const point = (value, name) => {
    const [lon, lat] = parseNumbers(value, 2, name);
    if (lon < -180 || lon > 180 || lat < -90 || lat > 90) {
      throw new Error(`${name} is outside valid longitude/latitude ranges.`);
    }
    const insideLon = west <= east ? lon >= west && lon <= east : lon >= west || lon <= east;
    if (!insideLon || lat < south || lat > north) {
      throw new Error(`${name} must be inside BOUNDS [west,south,east,north].`);
    }
    return [lon, lat];
  };

  if (west < -180 || west > 180 || east < -180 || east > 180 ||
      south < -90 || north > 90 || south > north) {
    throw new Error('BOUNDS contains out-of-range coordinates or inverted latitude bounds.');
  }

  return {
    bounds: [west, south, east, north],
    health: point(health, 'HEALTH_COORD'),
    origin: point(origin, 'ORIGIN'),
    destination: point(destination, 'DESTINATION')
  };
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  try {
    const [, , bounds, health, origin, destination] = process.argv;
    validateRegionInputs({ bounds, health, origin, destination });
    process.stdout.write('Regional deployment coordinates validated.\n');
  } catch (error) {
    process.stderr.write(error.message + '\n');
    process.exitCode = 2;
  }
}
