/** 设置里的学校 VPN：登录、短信二次认证、启停与退出。 */

import { api } from "../api.js";
import { h, on } from "../dom.js";
import { icon } from "../icons.js";
import { confirmDialog } from "../components/dialog.js";
import { showToast } from "../components/toast.js";
import * as T from "../time.js";

const VPN_DOCS = "https://vpn.nufe.edu.cn/portal";

export function createVpnSection({ vpn, studentId, onChange } = {}) {
  let state = { enabled: false, logged_in: false, student_id: studentId || "", updated_at: null, ...(vpn || {}) };
  let busy = false;
  let smsFlow = null;
  let smsTimer = 0;

  const statusPill = h("span", { class: "pill" }, "未登录");
  const statusText = h("p", { class: "hint" });
  const error = h("p", { class: "form-error", role: "status" });
  const details = h("dl", { class: "kv vpn-details" });

  const loginBtn = h("button", {
    type: "button", class: "btn btn-primary btn-sm", onClick: () => showLogin(),
  }, "登录学校 VPN");
  const toggleBtn = h("button", { type: "button", class: "btn btn-sm", hidden: true, onClick: () => toggle() }, "启用 VPN");
  const disconnectBtn = h("button", {
    type: "button", class: "btn btn-sm btn-ghost", hidden: true, onClick: () => disconnect(),
  }, "退出并删除会话");

  const password = h("input", {
    id: "vpn-password", name: "password", type: "password", autocomplete: "current-password",
    maxlength: "128", required: "", placeholder: "统一身份认证密码",
  });
  const submitBtn = h("button", { type: "submit", class: "btn btn-primary btn-sm" }, "登录并启用");
  const cancelBtn = h("button", { type: "button", class: "btn btn-sm btn-ghost", onClick: () => hideLogin() }, "取消");
  const loginForm = h("form", { class: "vpn-login", hidden: true, novalidate: "" },
    h("div", { class: "vpn-account" },
      h("span", { class: "muted" }, "VPN 账号"),
      h("strong", {}, state.student_id || "当前学号")),
    h("div", { class: "field" },
      h("label", { class: "field-label", for: "vpn-password" }, "统一身份认证密码"),
      password),
    h("p", { class: "hint" }, "密码只用于本次登录，不会保存；学校要求短信验证时会在下方继续。"),
    h("div", { class: "button-row" }, submitBtn, cancelBtn));

  const smsPhone = h("p", { class: "hint" });
  const smsCode = h("input", {
    id: "vpn-sms-code", name: "code", type: "text", inputmode: "numeric", autocomplete: "one-time-code",
    maxlength: "10", required: "", placeholder: "短信验证码",
  });
  const smsSendBtn = h("button", { type: "button", class: "btn btn-sm", onClick: () => sendSms() }, "重新发送");
  const smsVerifyBtn = h("button", { type: "submit", class: "btn btn-primary btn-sm" }, "验证并启用");
  const smsCancelBtn = h("button", { type: "button", class: "btn btn-sm btn-ghost", onClick: () => hideLogin() }, "取消");
  const smsForm = h("form", { class: "vpn-login", hidden: true, novalidate: "" },
    h("h4", {}, "短信验证"),
    smsPhone,
    h("div", { class: "vpn-sms-row" },
      h("div", { class: "field" },
        h("label", { class: "field-label", for: "vpn-sms-code" }, "短信验证码"),
        smsCode),
      smsSendBtn),
    h("div", { class: "button-row" }, smsVerifyBtn, smsCancelBtn));

  const actions = h("div", { class: "button-row vpn-actions" }, loginBtn, toggleBtn, disconnectBtn,
    h("a", { class: "btn btn-sm btn-ghost", href: VPN_DOCS, target: "_blank", rel: "noopener noreferrer" },
      "学校官方 VPN"));
  const el = h("div", { class: "vpn-settings" },
    h("div", { class: "vpn-status" }, statusPill, statusText),
    details,
    actions,
    loginForm,
    smsForm,
    error,
    h("details", { class: "vpn-help" },
      h("summary", {}, "关于学校 VPN 通道"),
      h("p", {}, "启用后，本账号的日常课表刷新、登录态保活、统一身份认证续期与抢课请求，都会通过服务器上的独立 EasyConnect 隧道访问学校教务系统。"),
      h("p", {}, "停用会立即切回校园网直连并停止本账号的 VPN 隧道；退出会同时清空学校 VPN 登录态。")));

  function render() {
    const status = !state.logged_in
      ? { text: "未登录", tone: "warn" }
      : state.enabled
        ? { text: "已启用", tone: "ok" }
        : { text: "已登录 · 当前直连", tone: "info" };
    statusPill.textContent = status.text;
    statusPill.className = `pill pill-${status.tone}`;
    statusText.textContent = state.enabled
      ? "日常刷新与抢课均通过你的学校 VPN 隧道访问教务系统。"
      : state.logged_in
        ? "VPN 会话已保存，但目前使用校园网直连；需要内网访问时可重新启用。"
        : "学校限制内网访问或需要 VPN 选课时，请先登录。登录后可随时暂停，恢复直连。";
    details.replaceChildren(...(state.logged_in ? [
      h("dt", {}, "VPN 账号"), h("dd", {}, state.student_id || "—"),
      h("dt", {}, "通道"), h("dd", {}, state.enabled ? "全部走 VPN" : "直连"),
      h("dt", {}, "最近登录"), h("dd", {}, state.updated_at ? T.relativeTime(state.updated_at) : "—"),
    ] : [h("dt", {}, "账号"), h("dd", {}, state.student_id || "—")]));
    details.hidden = !state.student_id;

    loginBtn.hidden = state.logged_in || !loginForm.hidden || !smsForm.hidden;
    toggleBtn.hidden = !state.logged_in;
    toggleBtn.textContent = state.enabled ? "暂停 VPN" : "启用 VPN";
    toggleBtn.classList.toggle("btn-primary", !state.enabled);
    disconnectBtn.hidden = !state.logged_in;
    for (const button of [loginBtn, toggleBtn, disconnectBtn, submitBtn, cancelBtn, smsVerifyBtn, smsCancelBtn]) {
      button.disabled = busy;
    }
    smsSendBtn.disabled = busy || Boolean(smsTimer);
    submitBtn.textContent = busy && !loginForm.hidden ? "正在登录…" : "登录并启用";
    smsVerifyBtn.textContent = busy && !smsForm.hidden ? "正在验证…" : "验证并启用";
  }

  function showLogin() {
    loginForm.hidden = false;
    smsForm.hidden = true;
    loginBtn.hidden = true;
    error.textContent = "";
    render();
    password.focus();
  }

  function hideLogin() {
    window.clearInterval(smsTimer);
    smsTimer = 0;
    smsFlow = null;
    loginForm.hidden = true;
    smsForm.hidden = true;
    password.value = "";
    smsCode.value = "";
    error.textContent = "";
    render();
  }

  function showSms(result) {
    loginForm.hidden = true;
    smsForm.hidden = false;
    smsFlow = result.flow_id;
    smsPhone.textContent = result.phone
      ? `验证码已发送到 ${result.phone}，请输入学校短信中的验证码。`
      : "学校已发送短信验证码，请输入短信中的验证码。";
    smsCode.value = "";
    error.textContent = result.error || "";
    startSmsCooldown(result.retry_after || 0);
    render();
    smsCode.focus();
  }

  function startSmsCooldown(seconds) {
    window.clearInterval(smsTimer);
    smsTimer = 0;
    let left = Math.max(0, Math.ceil(seconds) || 0);
    if (!left) {
      smsSendBtn.disabled = false;
      smsSendBtn.textContent = "重新发送";
      return;
    }
    smsTimer = window.setInterval(() => {
      left -= 1;
      if (left <= 0) {
        window.clearInterval(smsTimer);
        smsTimer = 0;
        smsSendBtn.disabled = busy;
        smsSendBtn.textContent = "重新发送";
      } else {
        smsSendBtn.textContent = `${left} 秒后可重发`;
      }
    }, 1000);
    smsSendBtn.disabled = true;
    smsSendBtn.textContent = `${left} 秒后可重发`;
  }

  async function refresh() {
    try {
      const next = await api.get("api/webvpn");
      apply(next);
    } catch (err) {
      error.textContent = err.message;
    }
  }

  function apply(next) {
    state = { ...state, ...next };
    render();
  }

  function changed(next) {
    apply(next);
    onChange?.(state);
    window.dispatchEvent(new CustomEvent("kb:vpn-changed", { detail: { ...state } }));
  }

  async function toggle() {
    if (busy) return;
    busy = true;
    error.textContent = "";
    render();
    try {
      const next = await api.post("api/webvpn/preference", { enabled: !state.enabled });
      changed(next);
      showToast(next.enabled ? "VPN 已启用，日常刷新与抢课将走隧道" : "VPN 已暂停，日常刷新恢复直连", { type: "success" });
    } catch (err) {
      error.textContent = err.message;
    } finally {
      busy = false;
      render();
    }
  }

  async function disconnect() {
    if (busy || !await confirmDialog({
      title: "退出学校 VPN？",
      message: "将停止 VPN 隧道并删除服务器上保存的 VPN 会话，日常刷新和抢课恢复直连。VPN 密码从未保存。",
      confirmText: "退出并删除",
      danger: true,
    })) return;
    busy = true;
    error.textContent = "";
    render();
    try {
      const result = await api.post("api/webvpn/disconnect");
      hideLogin();
      changed(result.webvpn);
      showToast("已退出并删除 VPN 会话", { type: "success" });
    } catch (err) {
      error.textContent = err.message;
    } finally {
      busy = false;
      render();
    }
  }

  on(loginForm, "submit", async (event) => {
    event.preventDefault();
    if (busy) return;
    if (!password.value) {
      error.textContent = "请输入统一身份认证密码";
      password.focus();
      return;
    }
    busy = true;
    error.textContent = "";
    render();
    try {
      const next = await api.post("api/webvpn/login", {
        username: state.student_id, password: password.value,
      });
      password.value = "";
      if (next.need === "sms") {
        showSms(next);
        return;
      }
      hideLogin();
      changed(next);
      showToast("学校 VPN 已登录，日常刷新和选课将使用 VPN 通道", { type: "success" });
    } catch (err) {
      error.textContent = err.message;
    } finally {
      password.value = "";
      busy = false;
      render();
    }
  });

  async function sendSms() {
    if (busy || !smsFlow) return;
    busy = true;
    error.textContent = "";
    render();
    try {
      const result = await api.post("api/webvpn/sms/send", { flow_id: smsFlow });
      showToast(result.message || "验证码已发送", { type: "success" });
      startSmsCooldown(result.retry_after || 60);
    } catch (err) {
      error.textContent = err.message;
    } finally {
      busy = false;
      render();
    }
  }

  on(smsForm, "submit", async (event) => {
    event.preventDefault();
    if (busy || !smsFlow) return;
    const code = smsCode.value.trim();
    if (!code) {
      error.textContent = "请输入短信验证码";
      smsCode.focus();
      return;
    }
    busy = true;
    error.textContent = "";
    render();
    try {
      const next = await api.post("api/webvpn/sms/verify", { flow_id: smsFlow, code });
      hideLogin();
      changed(next);
      showToast("学校 VPN 短信验证通过，日常刷新和选课将使用 VPN 通道", { type: "success" });
    } catch (err) {
      error.textContent = err.message;
    } finally {
      busy = false;
      render();
    }
  });

  render();
  refresh();

  return {
    el,
    focus() {
      el.scrollIntoView({ behavior: "smooth", block: "start" });
      if (!state.logged_in) showLogin();
    },
    destroy() {
      window.clearInterval(smsTimer);
      smsTimer = 0;
    },
  };
}
