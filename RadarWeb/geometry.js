const point = value => value && Number.isFinite(value.x) && Number.isFinite(value.y);

export function resolveTransform(frame, map) {
  if (!frame || !map) return null;
  const supplied = frame.mapTransform;
  const transform = supplied?.version === 1 ? supplied : frame.worldOriginValid ? {
    origin: frame.worldOrigin,
    center: map.center,
    extent: map.extent,
    rotationType: map.rotationType
  } : null;
  if (!transform || !point(transform.origin) || !point(transform.center) || !point(transform.extent) ||
      transform.extent.x <= 1 || transform.extent.y <= 1 || ![0, 1, 2].includes(transform.rotationType)) return null;
  return transform;
}

export function projectWorld(position, transform) {
  if (!point(position) || !transform) return null;
  let u = .5 + (position.x + transform.origin.x - transform.center.x) / (2 * transform.extent.x);
  let v = .5 + (position.y + transform.origin.y - transform.center.y) / (2 * transform.extent.y);
  if (transform.rotationType === 1) [u, v] = [1 - v, u];
  if (transform.rotationType === 2) [u, v] = [v, 1 - u];
  return { u, v };
}

export function projectHeading(degrees, transform) {
  const radians = Number.isFinite(degrees) ? degrees * Math.PI / 180 : 0;
  let x = Math.cos(radians) / transform.extent.x;
  let y = Math.sin(radians) / transform.extent.y;
  if (transform.rotationType === 1) [x, y] = [-y, x];
  if (transform.rotationType === 2) [x, y] = [y, -x];
  return Math.atan2(y, x);
}

export function distanceMeters(a, b) {
  if (!point(a) || !point(b)) return 0;
  return Math.hypot(a.x - b.x, a.y - b.y, (a.z || 0) - (b.z || 0)) / 100;
}
