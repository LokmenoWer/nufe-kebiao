"""邮件 HTML 模板：仅使用内联样式和表格布局，兼容常见桌面与手机邮箱。"""
from __future__ import annotations

from html import escape

_BRAND = "南财课表"
_INK = "#202929"
_MUTED = "#69716f"
_TEAL = "#25414a"
_GOLD = "#c9a74e"


def _e(value: object) -> str:
    return escape(str(value), quote=True)


def _p(text: object, *, muted: bool = False) -> str:
    color = _MUTED if muted else "#3d4947"
    return (f'<p style="margin:0 0 18px;color:{color};font-size:15px;line-height:1.8;">'
            f'{_e(text)}</p>')


def _note(label: str, text: object, *, warning: bool = False) -> str:
    background = "#fff8e8" if warning else "#f3f7f6"
    border = "#e7c979" if warning else "#dce8e4"
    label_color = "#8a6418" if warning else _TEAL
    return f'''<table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="margin:0 0 22px;background:{background};border:1px solid {border};border-radius:10px;">
<tr><td style="padding:16px 18px;">
<div style="margin:0 0 5px;color:{label_color};font-size:12px;font-weight:700;letter-spacing:.08em;">{_e(label)}</div>
<div style="color:#3d4947;font-size:14px;line-height:1.7;word-break:break-word;">{_e(text)}</div>
</td></tr></table>'''


def _button(url: str, label: str) -> str:
    href = _e(url)
    return f'''<table role="presentation" cellpadding="0" cellspacing="0" style="margin:26px 0 12px;">
<tr><td style="background:{_TEAL};border-radius:8px;">
<a href="{href}" target="_blank" style="display:inline-block;padding:13px 24px;color:#ffffff;font-size:14px;font-weight:700;line-height:20px;text-decoration:none;">{_e(label)}&nbsp;&nbsp;→</a>
</td></tr></table>
<p style="margin:0 0 4px;color:{_MUTED};font-size:12px;line-height:1.6;">按钮无法打开时，复制此链接到浏览器：</p>
<p style="margin:0;color:#557b79;font-size:12px;line-height:1.6;word-break:break-all;"><a href="{href}" target="_blank" style="color:#557b79;">{href}</a></p>'''


def _page(title: str, content: str, base_url: str, *, preheader: str, badge: str = "消息通知",
          action: str = "打开南财课表", warning: bool = False) -> str:
    url = f"{base_url}/"
    badge_background = "#fff1e8" if warning else "#e8f2ef"
    badge_color = "#a54716" if warning else "#37626a"
    return f'''<!doctype html>
<html lang="zh-CN">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<meta name="color-scheme" content="light">
<meta name="supported-color-schemes" content="light">
<title>{_e(title)}</title>
<!--[if mso]><style>table,td,a,span,div,p,h1{{font-family:Arial,sans-serif !important;}}</style><![endif]-->
</head>
<body style="margin:0;padding:0;background:#f3f2ed;font-family:-apple-system,BlinkMacSystemFont,'Segoe UI','PingFang SC','Microsoft YaHei',Arial,sans-serif;">
<div style="display:none;max-height:0;overflow:hidden;opacity:0;color:transparent;">{_e(preheader)}</div>
<table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="background:#f3f2ed;">
<tr><td align="center" style="padding:32px 14px;">
<table role="presentation" width="600" cellpadding="0" cellspacing="0" style="width:100%;max-width:600px;border-collapse:separate;">
<tr><td style="padding:26px 32px;background:{_TEAL};border-bottom:3px solid {_GOLD};border-radius:14px 14px 0 0;">
<table role="presentation" cellpadding="0" cellspacing="0"><tr>
<td width="36" height="36" align="center" style="width:36px;height:36px;background:#ffffff;border-radius:8px;color:{_TEAL};font-size:19px;font-weight:800;">课</td>
<td style="padding-left:12px;color:#ffffff;font-size:18px;font-weight:700;letter-spacing:.04em;">{_BRAND}<div style="margin-top:3px;color:#c9d9dc;font-size:10px;font-weight:400;letter-spacing:.12em;">NUFE TIMETABLE</div></td>
</tr></table>
</td></tr>
<tr><td style="padding:32px;background:#ffffff;">
<div style="display:inline-block;margin:0 0 14px;padding:5px 10px;background:{badge_background};border-radius:20px;color:{badge_color};font-size:11px;font-weight:700;letter-spacing:.08em;">{_e(badge)}</div>
<h1 style="margin:0 0 22px;color:{_INK};font-size:24px;line-height:1.4;font-weight:750;">{_e(title)}</h1>
{content}
{_button(url, action)}
</td></tr>
<tr><td style="padding:22px 30px 4px;text-align:center;">
<p style="margin:0 0 8px;color:{_MUTED};font-size:12px;line-height:1.7;">{_BRAND}（非官方第三方工具）自动发送，请勿直接回复。</p>
<p style="margin:0;color:{_MUTED};font-size:12px;line-height:1.7;">可在网站「设置 → 邮件通知」中管理提醒或解绑邮箱。<br><a href="{_e(url)}" target="_blank" style="color:#557b79;text-decoration:underline;">管理邮件通知</a></p>
</td></tr>
</table>
</td></tr>
</table>
</body>
</html>'''


def verification(code: str, ttl_minutes: int, base_url: str) -> str:
    content = (
        _p("你正在绑定通知邮箱。输入以下验证码，完成验证后即可接收课表与教务提醒。")
        + f'''<table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="margin:4px 0 20px;background:#f3f7f6;border:1px solid #dce8e4;border-radius:12px;">
<tr><td align="center" style="padding:24px 16px 20px;">
<div style="margin-bottom:9px;color:{_MUTED};font-size:12px;letter-spacing:.12em;">邮箱验证码</div>
<div style="color:{_TEAL};font-family:'SFMono-Regular',Consolas,'Liberation Mono',monospace;font-size:36px;font-weight:800;line-height:1.3;letter-spacing:10px;text-indent:10px;">{_e(code)}</div>
<div style="margin-top:10px;color:{_MUTED};font-size:12px;">{ttl_minutes} 分钟内有效</div>
</td></tr></table>'''
        + _p("如果这不是你本人的操作，直接忽略这封邮件即可，邮箱不会被绑定。", muted=True)
    )
    return _page("验证你的通知邮箱", content, base_url, preheader=f"验证码 {code}，{ttl_minutes} 分钟内有效",
                 badge="邮箱验证", action="前往完成验证")


def test(base_url: str) -> str:
    content = (
        _p("邮件通知已经配置成功。之后有课表变动、成绩发布或刷新异常时，我们会通过这里及时告诉你。")
        + _note("收信小提示", "如果邮件进了垃圾箱，请把发件人加入通讯录或白名单，避免错过后续提醒。")
    )
    return _page("通知连接成功", content, base_url, preheader="邮件通知已经配置成功", badge="测试邮件")


def device_bound(device_name: str, base_url: str) -> str:
    content = (
        _p("有一台新设备刚刚绑定了你的安卓 App，可以读取你的姓名、学号等个人信息。")
        + _note("新设备", device_name, warning=True)
        + _p("如果不是你本人操作，请尽快前往「设置 → 安卓 App」撤销设备，并重新生成绑定链接。")
    )
    return _page("新设备绑定提醒", content, base_url, preheader=f"新设备 {device_name} 绑定了安卓 App",
                 badge="安全提醒", action="检查绑定设备", warning=True)


def refresh_paused(status: str, message: str, base_url: str) -> str:
    failed = status == "error"
    title = "自动刷新连续失败" if failed else "需要重新登录"
    lead = ("后台自动刷新连续失败，系统会继续按退避间隔重试。如果学校系统正常但一直失败，可以打开网站手动刷新或重新登录。"
            if failed else
            "后台自动刷新已暂停。学校统一身份认证需要你完成一次登录（或验证码 / 二次认证），在此之前，课表和日历订阅都不会更新。")
    content = _p(lead) + _note("本次原因", message, warning=True)
    return _page(title, content, base_url, preheader=lead, badge="刷新异常", action="前往处理", warning=True)


def _items(items: list[str], limit: int) -> str:
    rows = []
    for item in items[:limit]:
        rows.append(f'''<tr><td valign="top" style="width:12px;padding:7px 0;color:#557b79;font-size:14px;line-height:1.6;">•</td>
<td style="padding:7px 0 7px 6px;color:#3d4947;font-size:14px;line-height:1.65;word-break:break-word;">{_e(item)}</td></tr>''')
    if len(items) > limit:
        rows.append(f'<tr><td></td><td style="padding:8px 0 0 6px;color:{_MUTED};font-size:12px;">另有 {len(items) - limit} 条，请打开网站查看</td></tr>')
    return f'<table role="presentation" width="100%" cellpadding="0" cellspacing="0">{"".join(rows)}</table>'


def _changes(added: list[str], removed: list[str], limit: int) -> str:
    content = []
    for title, items, color in (("新增 / 调整后", added, "#248a3d"), ("取消 / 调整前", removed, "#9a5b50")):
        if items:
            content.append(f'''<div style="margin:22px 0 4px;padding-bottom:7px;border-bottom:1px solid #e8ecea;color:{color};font-size:13px;font-weight:700;">{title}<span style="float:right;color:{_MUTED};font-size:11px;font-weight:400;">{len(items)} 条</span></div>{_items(items, limit)}''')
    return "".join(content)


def timetable_changed(semester_name: str, added: list[str], removed: list[str], base_url: str, limit: int = 15) -> str:
    content = _p(f"{semester_name} 的课表有变动，请留意最新的上课时间与地点。") + _changes(added, removed, limit) + _p("具体安排以教务系统为准。", muted=True)
    return _page("课表有变动", content, base_url, preheader=f"{semester_name} 的课表有变动", badge="课表更新", action="查看最新课表")


def exams_changed(added: list[str], removed: list[str], base_url: str, limit: int = 15) -> str:
    content = _p("教务系统的考试安排有变动，请及时核对考试时间与地点。") + _changes(added, removed, limit) + _p("具体安排以教务系统为准。", muted=True)
    return _page("考试安排有变动", content, base_url, preheader="教务系统的考试安排有变动", badge="考试提醒", action="查看考试安排")


def grades_published(semester_name: str, grades: list[str], base_url: str, limit: int = 15) -> str:
    content = _p(f"{semester_name} 有新成绩发布或成绩更新。") + _items(grades, limit)
    return _page("新成绩已发布", content, base_url, preheader=f"{semester_name} 有新成绩发布或更新", badge="成绩提醒", action="查看成绩")


def notices_published(titles: list[str], base_url: str, limit: int = 15) -> str:
    content = _p("教务系统发布了新通知，打开网站查看完整内容。") + _items(titles, limit)
    return _page("教务系统有新通知", content, base_url, preheader=f"收到 {len(titles)} 条教务新通知", badge="教务通知", action="查看通知")
