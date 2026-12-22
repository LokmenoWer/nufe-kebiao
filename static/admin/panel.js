/** 方向键循环切换，其他按键交给浏览器（例如 Tab 离开导航）。 */
export function tabIndexForKey(key, index, length) {
  switch (key) {
    case "Home": return 0;
    case "End": return length - 1;
    case "ArrowLeft": return (index + length - 1) % length;
    case "ArrowRight": return (index + 1) % length;
    default: return null;
  }
}

/** 后台轮询让位于正在进行的请求。切换视图、修改筛选和退出会使旧结果失效。 */
export function createPanelLoader({ onBusy, onError, timeoutMs = 25_000 }) {
  let current = null;

  function cancel() {
    if (!current) return;
    current.abort();
    current = null;
    onBusy(false);
  }

  async function load(fetchData, render, background = false) {
    if (background && current) return;
    current?.abort();
    const controller = new AbortController();
    current = controller;
    const timeout = setTimeout(() => controller.abort(), timeoutMs);
    onBusy(true);
    try {
      const data = await fetchData(controller.signal);
      if (current === controller && !controller.signal.aborted) render(data);
    } catch (error) {
      if (current === controller) {
        onError(controller.signal.aborted ? new Error("请求超时，请检查网络连接") : error);
      }
    } finally {
      clearTimeout(timeout);
      if (current === controller) {
        current = null;
        onBusy(false);
      }
    }
  }

  return { cancel, load };
}
