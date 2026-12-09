import { api } from "../api.js";
import { h, on } from "../dom.js";
import { confirmDialog } from "./dialog.js";
import { showToast } from "./toast.js";

export function createWebVpnPanel({ onChanged } = {}) {
  let state = { enabled: false, logged_in: false };
  let busy = false;
  let smsFlow = null;
  let smsTimer = 0;

  const badge = h("span", { class: "pill" }, "未登录");
  const hint = h("p", { class: "hint" }, "登录官方 EasyConnect 后，日常课表刷新、保活和抢课请求都通过你的独立 VPN 隧道访问教务系统。VPN 密码只用于本次登录，不会保存。");
  const error = h("p", { class: "form-error", role: "status" });
  const loginBtn = h("button", { type: "button", class: "btn btn-sm", onClick: () => showLogin() }, "登录学校 VPN");
  const toggleBtn = h("button", { type: "button", class: "btn btn-sm", hidden: true, onClick: () => toggle() }, "启用 VPN");
  const disconnectBtn = h("button", { type: "button", class: "btn btn-sm btn-ghost", hidden: true, onClick: () => disconnect() }, "退出并删除 VPN 会话");
  const username = h("input", {
    name: "username", type: "text", inputmode: "numeric", autocomplete: "username",
    maxlength: "20", required: "", placeholder: "学号", "aria-label": "VPN 学号",
  });
  const password = h("input", {
    name: "password", type: "password", autocomplete: "current-password",
    maxlength: "128", required: "", placeholder: "统一身份认证密码", "aria-label": "VPN 密码",
  });
  const submitBtn = h("button", { type: "submit", class: "btn btn-primary btn-sm" }, "登录并启用");
  const cancelBtn = h("button", { type: "button", class: "btn btn-ghost btn-sm", onClick: () => hideLogin() }, "取消");
  const form = h("form", { class: "selection-vpn-login", hidden: true, novalidate: "" },
    h("div", { class: "selection-vpn-fields" }, username, password),
    h("div", { class: "button-row" }, submitBtn, cancelBtn));
  const smsPhone = h("p", { class: "hint" });
  const smsCode = h("input", {
    name: "code", type: "text", inputmode: "numeric", autocomplete: "one-time-code",
    maxlength: "10", required: "", placeholder: "短信验证码", "aria-label": "VPN 短信验证码",
  });
  const smsSendBtn = h("button", { type: "button", class: "btn btn-sm", onClick: () => sendSms() }, "重新发送");
  const smsVerifyBtn = h("button", { type: "submit", class: "btn btn-primary btn-sm" }, "验证并启用");
  const smsCancelBtn = h("button", { type: "button", class: "btn btn-ghost btn-sm", onClick: () => hideLogin() }, "取消");
  const smsForm = h("form", { class: "selection-vpn-login", hidden: true, novalidate: "" },
    smsPhone,
    h("div", { class: "selection-vpn-fields" }, smsCode, smsSendBtn),
    h("div", { class: "button-row" }, smsVerifyBtn, smsCancelBtn));
  const actions = h("div", { class: "button-row" }, loginBtn, toggleBtn, disconnectBtn,
    h("a", { class: "btn btn-sm btn-ghost", href: "https://vpn.nufe.edu.cn/portal", target: "_blank", rel: "noopener noreferrer" }, "学校官方 VPN"));
  const el = h("section", { class: "selection-vpn", "aria-label": "学校 VPN" },
    h("div", { class: "selection-vpn-title" }, h("strong", {}, "学校 VPN 内网通道"), badge),
    hint, error, actions, form, smsForm);

  function render() {
    badge.textContent = state.enabled ? "全部走 VPN" : state.logged_in ? "已登录 · 当前直连" : "未登录";
    loginBtn.hidden = state.logged_in || !smsForm.hidden;
    toggleBtn.hidden = !state.logged_in;
    toggleBtn.textContent = state.enabled ? "停用 VPN" : "启用 VPN";
    disconnectBtn.hidden = !state.logged_in;
    for (const button of [loginBtn, toggleBtn, disconnectBtn, submitBtn, cancelBtn, smsVerifyBtn, smsCancelBtn]) {
      button.disabled = busy;
    }
    smsSendBtn.disabled = busy || Boolean(smsTimer);
    submitBtn.textContent = busy && form.hidden === false ? "正在登录…" : "登录并启用";
    smsVerifyBtn.textContent = busy && smsForm.hidden === false ? "正在验证…" : "验证并启用";
  }

  function showLogin() {
    smsForm.hidden = true;
    form.hidden = false;
    loginBtn.hidden = true;
    error.textContent = "";
    password.focus();
  }

  function hideLogin() {
    window.clearInterval(smsTimer);
    smsTimer = 0;
    smsFlow = null;
    form.hidden = true;
    smsForm.hidden = true;
    password.value = "";
    smsCode.value = "";
    error.textContent = "";
    render();
  }

  function showSms(result) {
    form.hidden = true;
    smsForm.hidden = false;
    smsFlow = result.flow_id;
    smsPhone.textContent = result.phone
      ? `验证码已发送到 ${result.phone}，请输入学校短信中的验证码。`
      : "学校已发送短信验证码，请输入短信中的验证码。";
    smsCode.value = "";
    error.textContent = result.error || "";
    startSmsCooldown(result.retry_after || 0);
    smsCode.focus();
    render();
  }

  function startSmsCooldown(seconds) {
    window.clearInterval(smsTimer);
    let left = Math.max(0, Math.ceil(seconds) || 0);
    if (!left) {
      smsSendBtn.disabled = false;
      smsSendBtn.textContent = "重新发送";
      return;
    }
    smsSendBtn.disabled = true;
    smsSendBtn.textContent = `${left} 秒后可重发`;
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
  }

  async function refresh() {
    try {
      state = await api.get("api/webvpn");
      if (!username.value) username.value = state.student_id || "";
      render();
    } catch (err) {
      error.textContent = err.message;
    }
  }

  async function changed(next) {
    state = next;
    render();
    await onChanged?.(state);
  }

  async function toggle() {
    if (busy) return;
    busy = true;
    error.textContent = "";
    render();
    try {
      await changed(await api.post("api/webvpn/preference", { enabled: !state.enabled }));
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
      message: "将退出学校官方 VPN 会话并删除服务器上保存的 VPN Cookie；选课会恢复直连。VPN 密码从未保存。",
      confirmText: "退出并删除",
      danger: true,
    })) return;
    busy = true;
    render();
    try {
      const result = await api.post("api/webvpn/disconnect");
      hideLogin();
      await changed(result.webvpn);
      showToast("已退出并删除 VPN 会话", { type: "success" });
    } catch (err) {
      error.textContent = err.message;
    } finally {
      busy = false;
      render();
    }
  }

  on(form, "submit", async (event) => {
    event.preventDefault();
    if (busy) return;
    if (!username.value.trim() || !password.value) {
      error.textContent = "请输入学号和统一身份认证密码";
      return;
    }
    busy = true;
    error.textContent = "";
    render();
    try {
      const next = await api.post("api/webvpn/login", {
        username: username.value.trim(), password: password.value,
      });
      password.value = "";
      if (next.need === "sms") {
        showSms(next);
        return;
      }
      hideLogin();
      await changed(next);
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
      return;
    }
    busy = true;
    error.textContent = "";
    render();
    try {
      const next = await api.post("api/webvpn/sms/verify", { flow_id: smsFlow, code });
      hideLogin();
      await changed(next);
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
  return { el, refresh, showLogin };
}
