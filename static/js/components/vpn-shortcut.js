/** 抢课页里的 VPN 快捷引导：只显示状态并跳转设置，不在这里登录。 */

import { api } from "../api.js";
import { h } from "../dom.js";
import { icon } from "../icons.js";

export function createVpnShortcut({ onOpenSettings, onChanged } = {}) {
  let state = null;
  let destroyed = false;

  const pill = h("span", { class: "pill" }, "检查中");
  const text = h("p", { class: "hint" });
  const button = h("button", {
    type: "button", class: "btn btn-sm selection-vpn-open",
    onClick: () => onOpenSettings?.(),
  }, icon("settings"), h("span", {}, "前往 VPN 设置"));

  const el = h("section", { class: "selection-vpn-shortcut", "aria-label": "学校 VPN 状态" },
    h("div", { class: "selection-vpn-shortcut-head" },
      h("div", { class: "selection-vpn-shortcut-title" },
        h("strong", {}, "学校 VPN"),
        pill),
      button),
    text);

  function render() {
    if (destroyed) return;
    if (!state) {
      pill.textContent = "检查中";
      pill.className = "pill";
      text.textContent = "正在检查学校 VPN 通道状态…";
      return;
    }
    const enabled = Boolean(state.enabled);
    const logged = Boolean(state.logged_in);
    pill.textContent = enabled ? "全部走 VPN" : logged ? "已登录 · 直连" : "未登录";
    pill.className = `pill pill-${enabled ? "ok" : logged ? "info" : "warn"}`;
    text.textContent = enabled
      ? "日常刷新与抢课正通过学校 VPN 隧道访问教务系统。"
      : logged
        ? "VPN 会话已保存但当前为直连；需要内网访问时可在设置中启用。"
        : "学校限制内网访问时，请先在设置中登录学校 VPN。";
  }

  async function refresh() {
    try {
      const next = await api.get("api/webvpn");
      if (destroyed) return;
      state = next;
      render();
    } catch (error) {
      if (destroyed) return;
      state = { enabled: false, logged_in: false };
      pill.textContent = "状态未知";
      pill.className = "pill pill-warn";
      text.textContent = `VPN 状态读取失败：${error.message}`;
    }
  }

  const onVpnChanged = (event) => {
    state = { ...(state || {}), ...(event.detail || {}) };
    render();
    onChanged?.(state);
  };
  window.addEventListener("kb:vpn-changed", onVpnChanged);

  render();
  refresh();

  return {
    el,
    refresh,
    destroy() {
      destroyed = true;
      window.removeEventListener("kb:vpn-changed", onVpnChanged);
    },
  };
}
