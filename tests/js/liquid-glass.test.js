import assert from "node:assert/strict";
import test from "node:test";

import { createRefractionMap, roundedRectDistance } from "../../web/src/lib/liquidGlass.js";

const pixel = (map, x, y) => Array.from(map.pixels.slice((y * map.width + x) * 4, (y * map.width + x) * 4 + 4));

test("圆角距离在中心为负，在外部为正", () => {
  assert.ok(roundedRectDistance(50, 30, 100, 60, 20) < 0);
  assert.equal(roundedRectDistance(50, 0, 100, 60, 20), 0);
  assert.ok(roundedRectDistance(-1, 30, 100, 60, 20) > 0);
});

test("液态玻璃中心与平坦区域保持中性", () => {
  const map = createRefractionMap(160, 64, 32);
  assert.deepEqual(pixel(map, 80, 32), [128, 128, 128, 255]);
  assert.deepEqual(pixel(map, 60, 32), [128, 128, 128, 255]);
});

test("左右边缘产生方向相反的对称折射", () => {
  const map = createRefractionMap(160, 64, 32);
  const left = pixel(map, 2, 32);
  const right = pixel(map, 157, 32);
  assert.ok(left[0] < 128);
  assert.ok(right[0] > 128);
  assert.ok(Math.abs(left[1] - 128) <= 1);
  assert.ok(Math.abs(right[1] - 128) <= 1);
  assert.ok(Math.abs(left[0] + right[0] - 256) <= 1);
});

test("胶囊外角落不发生位移，位移量随控件尺寸受限", () => {
  const map = createRefractionMap(120, 48, 24);
  assert.deepEqual(pixel(map, 0, 0), [128, 128, 128, 255]);
  assert.ok(map.displacement <= 14);
  assert.equal(createRefractionMap(48, 44, 22).displacement, 6);
});
