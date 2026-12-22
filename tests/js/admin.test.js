import assert from "node:assert/strict";
import { test } from "node:test";
import { createPanelLoader, tabIndexForKey } from "../../static/admin/panel.js";

test("管理员导航支持键盘首尾切换，保留 Tab 键的默认行为", () => {
  assert.equal(tabIndexForKey("Home", 3, 5), 0);
  assert.equal(tabIndexForKey("End", 1, 5), 4);
  assert.equal(tabIndexForKey("ArrowLeft", 0, 5), 4);
  assert.equal(tabIndexForKey("ArrowRight", 4, 5), 0);
  assert.equal(tabIndexForKey("Tab", 0, 5), null);
});

test("自动刷新不重入，过期的响应不能覆盖新页面", async () => {
  const results = [];
  const loader = createPanelLoader({ onBusy() {}, onError: assert.fail });
  let finish;
  let signal;
  const first = loader.load((s) => {
    signal = s;
    return new Promise((resolve) => { finish = resolve; });
  }, (data) => results.push(data));
  await loader.load(assert.fail, assert.fail, true);
  assert.equal(signal.aborted, false);
  await loader.load(() => "新页面", (data) => results.push(data));
  assert.equal(signal.aborted, true);
  finish("旧页面");
  await first;
  assert.deepEqual(results, ["新页面"]);
});

test("退出时取消请求，不显示过期错误或数据", async () => {
  const states = [];
  const loader = createPanelLoader({ onBusy: (busy) => states.push(busy), onError: assert.fail });
  const work = loader.load(() => Promise.reject(new Error("失效")), assert.fail);
  loader.cancel();
  await work;
  assert.deepEqual(states, [true, false]);
});

test("超时显示错误，下一次轮询仍可恢复", async () => {
  const messages = [];
  const loader = createPanelLoader({
    onBusy() {},
    onError: (err) => messages.push(err.message),
    timeoutMs: 10,
  });
  await loader.load((signal) => new Promise((_, reject) => {
    signal.addEventListener("abort", () => reject(signal.reason));
  }), assert.fail);
  assert.match(messages[0], /超时/);
  await loader.load(() => "已恢复", (data) => messages.push(data), true);
  assert.equal(messages[1], "已恢复");
});
