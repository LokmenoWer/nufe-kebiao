import assert from "node:assert/strict";
import test from "node:test";

import { mergeLoginResult } from "../../web/src/lib/login.js";

const start = { need: "qr", flow_id: "flow-a", qr_status: "waiting", qr_image: "data:image/png;base64,AAAA" };

test("扫码轮询保留同一流程的二维码图片", () => {
  const next = mergeLoginResult(start, { need: "qr", flow_id: "flow-a", qr_status: "scanned" });
  assert.equal(next.qr_image, start.qr_image);
  assert.equal(next.qr_status, "scanned");
});

test("刷新二维码时使用响应里的新图片", () => {
  const next = mergeLoginResult(start, { ...start, qr_image: "data:image/png;base64,BBBB" });
  assert.equal(next.qr_image, "data:image/png;base64,BBBB");
});

test("新流程与其他验证步骤不沿用旧二维码", () => {
  const fresh = mergeLoginResult(start, { need: "qr", flow_id: "flow-b", qr_status: "waiting" });
  assert.equal(fresh.qr_image, undefined);
  const captcha = mergeLoginResult(start, { need: "captcha", flow_id: "flow-a", captcha_image: "captcha" });
  assert.deepEqual(captcha, { need: "captcha", flow_id: "flow-a", captcha_image: "captcha" });
});
