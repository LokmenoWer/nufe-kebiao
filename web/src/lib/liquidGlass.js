const IOR = 1.45;
const clamp = (value, min, max) => Math.min(max, Math.max(min, value));

export function roundedRectDistance(x, y, width, height, radius) {
  const r = Math.min(radius, width / 2, height / 2);
  const qx = Math.abs(x - width / 2) - (width / 2 - r);
  const qy = Math.abs(y - height / 2) - (height / 2 - r);
  return Math.hypot(Math.max(qx, 0), Math.max(qy, 0)) + Math.min(Math.max(qx, qy), 0) - r;
}

export function createRefractionMap(width, height, radius = 999) {
  const w = Math.max(1, Math.round(width));
  const h = Math.max(1, Math.round(height));
  const bevel = clamp(Math.min(w, h) * 0.28, 4, 20);
  const displacement = Math.min(14, w / 8, h / 3);
  const pixels = new Uint8ClampedArray(w * h * 4);

  for (let y = 0; y < h; y += 1) {
    for (let x = 0; x < w; x += 1) {
      const index = (y * w + x) * 4;
      const distance = roundedRectDistance(x + 0.5, y + 0.5, w, h, radius);
      const curve = clamp(-distance / bevel, 0, 1);
      let red = 128;
      let green = 128;
      if (distance <= 0 && curve < 1) {
        const epsilon = 0.5;
        const nx = roundedRectDistance(x + 0.5 + epsilon, y + 0.5, w, h, radius) - roundedRectDistance(x + 0.5 - epsilon, y + 0.5, w, h, radius);
        const ny = roundedRectDistance(x + 0.5, y + 0.5 + epsilon, w, h, radius) - roundedRectDistance(x + 0.5, y + 0.5 - epsilon, w, h, radius);
        const length = Math.hypot(nx, ny) || 1;
        const theta = (1 - curve) * Math.PI / 2;
        const refracted = Math.asin(Math.sin(theta) / IOR);
        const bend = clamp(Math.tan(theta - refracted), 0, 1.8) / 1.8;
        red += nx / length * bend * 127;
        green += ny / length * bend * 127;
      }
      pixels[index] = red;
      pixels[index + 1] = green;
      pixels[index + 2] = 128;
      pixels[index + 3] = 255;
    }
  }
  return { width: w, height: h, pixels, displacement };
}
