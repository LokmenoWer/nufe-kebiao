"""代理订阅解析与校园本机节点合并。

内部统一使用 Clash/Mihomo 节点字段；输出时再转换成目标核心。原始配置的 DNS、
规则和其他高级字段尽量保留，无法安全转换的节点会明确报错，绝不静默丢弃。
"""
from __future__ import annotations

import base64
import copy
import json
import re
from dataclasses import dataclass
from typing import Any
from urllib.parse import parse_qs, unquote, urlparse

import yaml

CAMPUS_NODE = "校园网（本机）"
CAMPUS_GROUP = "校园网"
DEFAULT_GROUP = "节点选择"
TARGETS = {"mihomo", "clash", "sing-box"}
MAX_NODES = 512
SUPPORTED = {"ss", "vmess", "vless", "trojan", "hysteria2", "hy2", "tuic", "socks", "socks5", "http"}


class FormatError(ValueError):
    pass


@dataclass
class DeviceProfile:
    port: int
    username: str
    password: str
    server_ips: list[str]


@dataclass
class Subscription:
    source_kind: str
    config: dict[str, Any]
    nodes: list[dict[str, Any]]
    groups: list[dict[str, Any]]
    rules: list[str]


def _b64(value: str) -> str:
    value = value.strip().replace("-", "+").replace("_", "/")
    value += "=" * (-len(value) % 4)
    try:
        return base64.b64decode(value, validate=True).decode("utf-8")
    except (ValueError, UnicodeDecodeError) as error:
        raise FormatError("订阅 Base64 编码无效") from error


def _json_b64(value: str) -> dict[str, Any]:
    try:
        data = json.loads(_b64(value))
    except json.JSONDecodeError as error:
        raise FormatError("订阅中的 JSON 无效") from error
    if not isinstance(data, dict):
        raise FormatError("订阅节点格式无效")
    return data


def _port(value: Any) -> int:
    try:
        port = int(value)
    except (TypeError, ValueError):
        raise FormatError("节点端口无效") from None
    if not 1 <= port <= 65535:
        raise FormatError("节点端口超出范围")
    return port


def _integer(value: Any, label: str) -> int:
    try:
        return int(value or 0)
    except (TypeError, ValueError):
        raise FormatError(f"节点 {label} 数值无效") from None


def _query(query: str) -> dict[str, str]:
    return {key: values[-1] for key, values in parse_qs(query, keep_blank_values=True).items()}


def _name(fragment: str, fallback: str) -> str:
    return unquote(fragment).strip() or fallback


def _transport(clash: dict[str, Any], network: str, query: dict[str, str]) -> None:
    if network in ("", "tcp"):
        if query.get("headerType") == "http":
            network = "http"
        else:
            return
    clash["network"] = network
    if network == "ws":
        headers = {}
        if query.get("host"):
            headers["Host"] = query["host"]
        clash["ws-opts"] = {"path": query.get("path", "/"), **({"headers": headers} if headers else {})}
    elif network == "grpc":
        clash["grpc-opts"] = {"grpc-service-name": query.get("serviceName", "")}
    elif network == "http":
        hosts = [query["host"]] if query.get("host") else []
        clash["http-opts"] = {"path": [query.get("path", "/")], **({"host": hosts} if hosts else {})}


def _tls(clash: dict[str, Any], query: dict[str, str]) -> None:
    security = query.get("security", "")
    if security in ("tls", "reality") or query.get("sni"):
        clash["tls"] = True
    if query.get("sni"):
        clash["servername"] = query["sni"]
    if query.get("allowInsecure", "") == "1" or query.get("insecure", "") == "1":
        clash["skip-cert-verify"] = True
    if query.get("alpn"):
        clash["alpn"] = query["alpn"].split(",")
    if query.get("fp"):
        clash["client-fingerprint"] = query["fp"]
    if security == "reality":
        clash["reality-opts"] = {"public-key": query.get("pbk", ""), "short-id": query.get("sid", "")}


def _apply_uri_scheme(common: dict[str, Any], scheme: str, host: str, username: str, password: str, query: dict[str, str]) -> dict[str, Any]:
    if scheme == "vmess":
        raise FormatError("VMess 节点缺少 JSON 配置")
    if scheme == "vless":
        common.update({"uuid": username, "udp": True})
        if query.get("flow"):
            common["flow"] = query["flow"]
        _tls(common, query)
        _transport(common, query.get("type", "tcp"), query)
    elif scheme == "trojan":
        common.update({"password": username or password, "udp": True, "sni": query.get("sni", host)})
        if query.get("allowInsecure") == "1":
            common["skip-cert-verify"] = True
        if query.get("alpn"):
            common["alpn"] = query["alpn"].split(",")
        _transport(common, query.get("type", "tcp"), query)
    elif scheme in ("hysteria2", "hy2"):
        _apply_hy2_uri(common, username, password, query)
    elif scheme == "tuic":
        _apply_tuic_uri(common, username, password, query)
    elif scheme in ("socks", "socks5"):
        common["type"] = "socks5"
        common["udp"] = True
        _set_optional_auth(common, username, password)
    elif scheme == "http":
        common["tls"] = query.get("tls") == "1"
        _set_optional_auth(common, username, password)
    return common


def _apply_hy2_uri(common: dict[str, Any], username: str, password: str, query: dict[str, str]) -> None:
    common["type"] = "hysteria2"
    common["password"] = username or password or query.get("auth", "")
    if query.get("sni"):
        common["sni"] = query["sni"]
    if query.get("insecure") == "1":
        common["skip-cert-verify"] = True
    if query.get("obfs"):
        common["obfs"] = query["obfs"]
        common["obfs-password"] = query.get("obfs-password", "")
    for key in ("up", "down"):
        if query.get(key):
            common[key] = query[key]


def _apply_tuic_uri(common: dict[str, Any], username: str, password: str, query: dict[str, str]) -> None:
    common.update({"uuid": username, "password": password})
    for source, target in (("congestion_control", "congestion-controller"), ("udp_relay_mode", "udp-relay-mode"), ("sni", "sni")):
        if query.get(source):
            common[target] = query[source]
    if query.get("alpn"):
        common["alpn"] = query["alpn"].split(",")
    if query.get("allow_insecure") == "1":
        common["skip-cert-verify"] = True


def _set_optional_auth(common: dict[str, Any], username: str, password: str) -> None:
    if username:
        common["username"] = username
    if password:
        common["password"] = password


def _parse_uri(uri: str, index: int) -> dict[str, Any]:
    try:
        parsed = urlparse(uri.strip())
    except ValueError:
        raise FormatError(f"第 {index} 个节点地址无效") from None
    scheme = parsed.scheme.lower()
    if scheme not in SUPPORTED:
        raise FormatError(f"第 {index} 个节点使用尚未支持的协议 {scheme or '未知'}")
    fallback = f"节点 {index}"
    name = _name(parsed.fragment, fallback)
    host = parsed.hostname or ""
    try:
        parsed_port = parsed.port
    except ValueError:
        raise FormatError(f"第 {index} 个节点端口无效") from None
    if scheme != "ss" and (not host or not parsed_port):
        raise FormatError(f"节点 {name} 缺少服务器或端口")
    if scheme == "ss":
        return _parse_ss(uri, parsed, name, fallback)
    common: dict[str, Any] = {"name": name, "type": scheme, "server": host, "port": _port(parsed_port)}
    return _apply_uri_scheme(common, scheme, host, unquote(parsed.username or ""), unquote(parsed.password or ""), _query(parsed.query))


def _parse_ss(uri: str, parsed, name: str, fallback: str) -> dict[str, Any]:
    # SIP002：ss://base64(method:password)@host:port；旧格式：ss://base64(method:password@host:port)
    host, port, userinfo = parsed.hostname, parsed.port, parsed.netloc.rsplit("@", 1)[0]
    query = _query(parsed.query)
    if host and port:
        decoded = unquote(userinfo)
        if ":" not in decoded:
            decoded = _b64(decoded)
    else:
        raw = uri.split("://", 1)[1].split("#", 1)[0].split("?", 1)[0]
        decoded = _b64(raw)
        match = re.match(r"(.+?)@(\[[^]]+\]|[^:]+):(\d+)$", decoded)
        if not match:
            raise FormatError(f"Shadowsocks 节点 {name} 格式无效")
        decoded, host, port = match.group(1), match.group(2).strip("[]"), int(match.group(3))
    if ":" not in decoded:
        raise FormatError(f"Shadowsocks 节点 {name} 缺少加密方式或密码")
    cipher, password = decoded.split(":", 1)
    result: dict[str, Any] = {"name": name or fallback, "type": "ss", "server": host,
                              "port": _port(port), "cipher": cipher, "password": password, "udp": True}
    if query.get("plugin"):
        pieces = unquote(query["plugin"]).split(";")
        result["plugin"] = pieces[0]
        opts: dict[str, Any] = {}
        for piece in pieces[1:]:
            if "=" in piece:
                key, value = piece.split("=", 1)
                opts[key] = value
            elif piece:
                opts[piece] = True
        result["plugin-opts"] = opts
    return result


def _parse_vmess(encoded: str, index: int) -> dict[str, Any]:
    raw = _json_b64(encoded)
    name = str(raw.get("ps") or f"节点 {index}")
    result: dict[str, Any] = {
        "name": name, "type": "vmess", "server": raw.get("add", ""), "port": _port(raw.get("port")),
        "uuid": raw.get("id", ""), "alterId": _integer(raw.get("aid"), "alterId"),
        "cipher": raw.get("scy") or "auto", "udp": True,
    }
    if not result["server"] or not result["uuid"]:
        raise FormatError(f"VMess 节点 {name} 缺少服务器或 UUID")
    query = {"host": str(raw.get("host") or ""), "path": str(raw.get("path") or "/"),
             "serviceName": str(raw.get("path") or ""), "sni": str(raw.get("sni") or "")}
    _transport(result, str(raw.get("net") or "tcp"), query)
    if raw.get("tls") == "tls":
        result["tls"] = True
        if raw.get("sni"):
            result["servername"] = raw["sni"]
        if str(raw.get("verify_cert", "1")) in ("0", "false"):
            result["skip-cert-verify"] = True
    if raw.get("alpn"):
        result["alpn"] = str(raw["alpn"]).split(",")
    return result


def _try_load_structured(text: str) -> Any:
    if text.startswith("{"):
        try:
            return json.loads(text)
        except json.JSONDecodeError:
            pass
    try:
        return yaml.safe_load(text)
    except yaml.YAMLError:
        return None


def parse_subscription(content: bytes | str) -> Subscription:
    if isinstance(content, str):
        content = content.encode()
    if len(content) > 5 * 1024 * 1024:
        raise FormatError("订阅内容超过 5 MiB")
    try:
        text = content.decode("utf-8-sig").strip()
    except UnicodeDecodeError:
        text = ""
    if not text:
        raise FormatError("订阅内容为空或不是 UTF-8 文本")
    data = _try_load_structured(text)
    if isinstance(data, dict) and isinstance(data.get("outbounds"), list):
        return _from_singbox(data)
    if isinstance(data, dict) and isinstance(data.get("proxies"), list):
        return _from_clash(data)
    compact = "".join(text.split())
    decoded = _b64(compact) if "://" not in compact else text
    lines = [line.strip() for line in decoded.splitlines() if line.strip() and not line.startswith("#")]
    if not lines:
        raise FormatError("订阅中没有节点")
    if len(lines) > MAX_NODES:
        raise FormatError(f"订阅节点超过 {MAX_NODES} 个上限")
    nodes = []
    for index, line in enumerate(lines, 1):
        if line.lower().startswith("vmess://"):
            nodes.append(_parse_vmess(line.split("://", 1)[1], index))
        else:
            nodes.append(_parse_uri(line, index))
    _check_names(nodes)
    return Subscription("share", {}, nodes, [], [])


def _check_names(nodes: list[dict[str, Any]]) -> None:
    if len(nodes) > MAX_NODES:
        raise FormatError(f"订阅节点超过 {MAX_NODES} 个上限")
    names = [str(node.get("name", "")) for node in nodes]
    if any(not name for name in names):
        raise FormatError("节点名称不能为空")
    if len(set(names)) != len(names):
        raise FormatError("订阅中存在重复节点名称")
    reserved = {CAMPUS_NODE, CAMPUS_GROUP, DEFAULT_GROUP, "DIRECT", "REJECT", "direct", "block"}
    collision = reserved.intersection(names)
    if collision:
        raise FormatError(f"节点名称与内置名称冲突：{sorted(collision)[0]}")


def _check_groups(groups: list[dict[str, Any]]) -> None:
    names = [str(group.get("name", "")) for group in groups]
    if any(not name for name in names) or len(set(names)) != len(names):
        raise FormatError("原订阅策略组名称为空或重复")
    if CAMPUS_GROUP in names:
        raise FormatError(f"原订阅策略组与内置名称 {CAMPUS_GROUP} 冲突")


def _from_clash(data: dict[str, Any]) -> Subscription:
    if len(data["proxies"]) > MAX_NODES:
        raise FormatError(f"订阅节点超过 {MAX_NODES} 个上限")
    nodes = []
    for index, raw in enumerate(data["proxies"], 1):
        if not isinstance(raw, dict):
            raise FormatError(f"第 {index} 个节点格式无效")
        node = copy.deepcopy(raw)
        if str(node.get("type", "")).lower() not in SUPPORTED:
            raise FormatError(f"节点 {node.get('name', index)} 的协议 {node.get('type')} 尚未支持")
        nodes.append(node)
    if not nodes:
        raise FormatError("订阅中没有可用节点")
    _check_names(nodes)
    groups = data.get("proxy-groups") or []
    if not isinstance(groups, list) or any(not isinstance(group, dict) for group in groups):
        raise FormatError("原订阅策略组格式无效")
    rules = data.get("rules") or []
    if not isinstance(rules, list) or any(not isinstance(rule, str) for rule in rules):
        raise FormatError("原订阅规则格式无效")
    _check_groups(groups)
    return Subscription("clash", copy.deepcopy(data), nodes, copy.deepcopy(groups), list(rules))


def _from_singbox(data: dict[str, Any]) -> Subscription:
    if len(data["outbounds"]) > MAX_NODES * 2:
        raise FormatError("订阅 outbound 数量异常")
    nodes, groups = [], []
    for index, raw in enumerate(data["outbounds"], 1):
        if not isinstance(raw, dict):
            raise FormatError(f"第 {index} 个 outbound 格式无效")
        kind = raw.get("type")
        if kind in ("direct", "block", "dns"):
            continue
        if kind in ("selector", "urltest"):
            group = {"name": raw.get("tag"), "type": "select" if kind == "selector" else "url-test",
                     "proxies": list(raw.get("outbounds") or [])}
            if raw.get("url"):
                group["url"] = raw["url"]
            if raw.get("interval"):
                group["interval"] = _seconds(raw["interval"])
            groups.append(group)
            continue
        if kind not in SUPPORTED and not (kind == "socks" or kind == "hysteria2"):
            raise FormatError(f"outbound {raw.get('tag', index)} 的协议 {kind} 尚未支持")
        nodes.append(_singbox_to_clash(raw))
    if not nodes:
        raise FormatError("订阅中没有可用节点")
    _check_names(nodes)
    route = data.get("route") or {}
    rules = _singbox_rules_to_clash(route.get("rules") or [])
    _check_groups(groups)
    return Subscription("sing-box", copy.deepcopy(data), nodes, groups, rules)


def _seconds(value: Any) -> int:
    match = re.match(r"(\d+)", str(value))
    return int(match.group(1)) if match else 300


def _apply_singbox_tls_to_clash(raw: dict[str, Any], kind: str, result: dict[str, Any]) -> None:
    tls = raw.get("tls") or {}
    if not tls.get("enabled"):
        return
    result["tls"] = True
    if tls.get("server_name"):
        result["servername" if kind in ("vmess", "vless") else "sni"] = tls["server_name"]
    if tls.get("insecure"):
        result["skip-cert-verify"] = True
    if tls.get("alpn"):
        result["alpn"] = tls["alpn"]
    reality = tls.get("reality") or {}
    if reality.get("enabled"):
        result["reality-opts"] = {"public-key": reality.get("public_key", ""), "short-id": reality.get("short_id", "")}
        utls = tls.get("utls") or {}
        if utls.get("fingerprint"):
            result["client-fingerprint"] = utls["fingerprint"]


def _singbox_to_clash(raw: dict[str, Any]) -> dict[str, Any]:
    kind = "socks5" if raw.get("type") == "socks" else raw.get("type")
    result: dict[str, Any] = {"name": raw.get("tag"), "type": kind, "server": raw.get("server"), "port": _port(raw.get("server_port"))}
    if not result["name"] or not result["server"]:
        raise FormatError("sing-box 节点缺少 tag 或 server")
    if kind == "ss":
        result.update({"cipher": raw.get("method"), "password": raw.get("password"), "udp": True})
    elif kind in ("vmess", "vless"):
        result.update({"uuid": raw.get("uuid"), "udp": True})
        if kind == "vmess":
            result.update({"alterId": raw.get("alter_id", 0), "cipher": raw.get("security", "auto")})
        elif raw.get("flow"):
            result["flow"] = raw["flow"]
    elif kind in ("trojan", "hysteria2", "tuic", "socks5", "http"):
        for key in ("password", "uuid"):
            if raw.get(key) is not None:
                result[key] = raw[key]
        if kind == "tuic":
            result["congestion-controller"] = raw.get("congestion_control", "bbr")
            result["udp-relay-mode"] = raw.get("udp_relay_mode", "native")
        if kind in ("socks5", "http") and raw.get("username"):
            result["username"] = raw["username"]
    _apply_singbox_tls_to_clash(raw, str(kind), result)
    transport = raw.get("transport") or {}
    if transport.get("type"):
        headers = transport.get("headers") or {}
        _transport(result, transport["type"], {"path": transport.get("path", "/"), "serviceName": transport.get("service_name", ""), "host": headers.get("Host", "")})
    return result


def _singbox_rules_to_clash(rules: list[Any]) -> list[str]:
    result: list[str] = []
    for raw in rules:
        if not isinstance(raw, dict) or not raw.get("outbound"):
            continue
        target = raw["outbound"]
        result.extend(f"DOMAIN-SUFFIX,{suffix},{target}" for suffix in raw.get("domain_suffix") or [])
        result.extend(f"DOMAIN,{domain},{target}" for domain in raw.get("domain") or [])
        result.extend(f"IP-CIDR,{cidr},{target},no-resolve" for cidr in raw.get("ip_cidr") or [])
        if raw.get("ip_is_private") and raw.get("action") == "route":
            result.append(f"IP-CIDR,10.0.0.0/8,{target},no-resolve")
            result.append(f"IP-CIDR,172.16.0.0/12,{target},no-resolve")
            result.append(f"IP-CIDR,192.168.0.0/16,{target},no-resolve")
    return result


def _clash_node(node: dict[str, Any]) -> dict[str, Any]:
    result = copy.deepcopy(node)
    if result.get("type") == "hy2":
        result["type"] = "hysteria2"
    if result.get("type") == "socks":
        result["type"] = "socks5"
    return result


def _tls_singbox(node: dict[str, Any]) -> dict[str, Any] | None:
    if not node.get("tls") and node["type"] not in ("trojan", "hysteria2", "tuic"):
        return None
    tls: dict[str, Any] = {"enabled": True}
    server_name = node.get("servername") or node.get("sni")
    if server_name:
        tls["server_name"] = server_name
    if node.get("skip-cert-verify"):
        tls["insecure"] = True
    if node.get("alpn"):
        tls["alpn"] = node["alpn"]
    reality = node.get("reality-opts") or {}
    if reality:
        tls["reality"] = {"enabled": True, "public_key": reality.get("public-key", ""),
                          "short_id": reality.get("short-id", "")}
        tls["utls"] = {"enabled": True, "fingerprint": node.get("client-fingerprint", "chrome")}
    return tls


def _singbox_transport(node: dict[str, Any]) -> dict[str, Any] | None:
    network = node.get("network")
    if not network or network == "tcp":
        return None
    transport: dict[str, Any] = {"type": network}
    if network == "ws":
        opts = node.get("ws-opts") or {}
        transport["path"] = opts.get("path", "/")
        if opts.get("headers"):
            transport["headers"] = opts["headers"]
    elif network == "grpc":
        transport["service_name"] = (node.get("grpc-opts") or {}).get("grpc-service-name", "")
    elif network == "http":
        opts = node.get("http-opts") or {}
        transport["path"] = (opts.get("path") or ["/"])[0]
        if opts.get("host"):
            transport["headers"] = {"Host": opts["host"][0]}
    return transport


def _singbox_node(node: dict[str, Any]) -> dict[str, Any]:
    kind = node["type"]
    kind = "socks" if kind == "socks5" else "hysteria2" if kind == "hy2" else kind
    if kind not in ("ss", "vmess", "vless", "trojan", "hysteria2", "tuic", "socks", "http"):
        raise FormatError(f"节点 {node.get('name')} 暂不能转换为 sing-box")
    result: dict[str, Any] = {"tag": node["name"], "type": kind, "server": node["server"], "server_port": _port(node["port"])}
    _apply_singbox_auth(result, kind, node)
    if kind == "hysteria2":
        _apply_singbox_hy2(result, node)
    tls = _tls_singbox(node)
    if tls:
        result["tls"] = tls
    transport = _singbox_transport(node)
    if transport:
        result["transport"] = transport
    return result


def _apply_singbox_auth(result: dict[str, Any], kind: str, node: dict[str, Any]) -> None:
    if kind == "ss":
        result.update({"method": node.get("cipher"), "password": node.get("password", "")})
    elif kind in ("vmess", "vless"):
        result["uuid"] = node.get("uuid", "")
        if kind == "vmess":
            result.update({"security": node.get("cipher", "auto"), "alter_id": _integer(node.get("alterId"), "alterId")})
        elif node.get("flow"):
            result["flow"] = node["flow"]
    elif kind in ("trojan", "hysteria2"):
        result["password"] = node.get("password", "")
    elif kind == "tuic":
        result.update({"uuid": node.get("uuid", ""), "password": node.get("password", ""),
                       "congestion_control": node.get("congestion-controller", "bbr"),
                       "udp_relay_mode": node.get("udp-relay-mode", "native")})
    elif kind in ("socks", "http"):
        if node.get("username"):
            result["username"] = node["username"]
        if node.get("password"):
            result["password"] = node["password"]


def _apply_singbox_hy2(result: dict[str, Any], node: dict[str, Any]) -> None:
    if node.get("obfs"):
        result["obfs"] = {"type": node["obfs"], "password": node.get("obfs-password", "")}
    for source, target in (("up", "up_mbps"), ("down", "down_mbps")):
        if node.get(source) and (match := re.match(r"\d+", str(node[source]))):
            result[target] = int(match.group())


def campus_node(device: DeviceProfile) -> dict[str, Any]:
    return {"name": CAMPUS_NODE, "type": "socks5", "server": "127.0.0.1", "port": device.port,
            "username": device.username, "password": device.password, "udp": False}


def _campus_rules(device: DeviceProfile, domains: list[str], cidrs: list[str]) -> tuple[list[str], list[dict[str, Any]]]:
    clash = ["DOMAIN-SUFFIX,vpn.nufe.edu.cn,DIRECT"]
    singbox: list[dict[str, Any]] = [{"domain_suffix": ["vpn.nufe.edu.cn"], "outbound": "direct"}]
    for ip in device.server_ips:
        clash.append(f"IP-CIDR,{ip}/32,DIRECT,no-resolve")
        singbox.append({"ip_cidr": [f"{ip}/32"], "outbound": "direct"})
    if domains:
        clash.extend(f"DOMAIN-SUFFIX,{domain},{CAMPUS_GROUP}" for domain in domains)
        singbox.append({"domain_suffix": domains, "outbound": CAMPUS_GROUP})
    if cidrs:
        clash.extend(f"IP-CIDR,{cidr},{CAMPUS_GROUP},no-resolve" for cidr in cidrs)
        singbox.append({"ip_cidr": cidrs, "outbound": CAMPUS_GROUP})
    return clash, singbox


def _default_groups(nodes: list[dict[str, Any]]) -> list[dict[str, Any]]:
    return [{"name": DEFAULT_GROUP, "type": "select", "proxies": [node["name"] for node in nodes] + ["DIRECT"]}]


def _render_clash(sub: Subscription, target: str, campus: dict[str, Any], campus_rules: list[str], domains: list[str]) -> tuple[bytes, str]:
    if target == "clash":
        unsupported = [node["name"] for node in sub.nodes if node.get("type") in ("vless", "hysteria2", "hy2", "tuic")]
        if unsupported:
            raise FormatError(f"旧版 Clash 不支持节点 {unsupported[0]} 的协议，请选择 Mihomo 或 sing-box")
    config = copy.deepcopy(sub.config) if sub.source_kind == "clash" else {
        "mixed-port": 7890, "allow-lan": False, "mode": "rule", "log-level": "info",
        "dns": {"enable": True, "enhanced-mode": "fake-ip", "fake-ip-filter": []},
    }
    for key in ("proxies", "proxy-groups", "rules"):
        config.pop(key, None)
    if isinstance(config.get("find-process-mode"), bool):
        config["find-process-mode"] = "strict" if config["find-process-mode"] else "off"
    config["proxies"] = [_clash_node(node) for node in sub.nodes] + [_clash_node(campus)]
    groups = copy.deepcopy(sub.groups) if sub.groups else _default_groups(sub.nodes)
    groups.append({"name": CAMPUS_GROUP, "type": "select", "proxies": [CAMPUS_NODE]})
    config["proxy-groups"] = groups
    config["rules"] = campus_rules + sub.rules
    if not any(rule.startswith("MATCH,") for rule in config["rules"]):
        config["rules"].append(f"MATCH,{DEFAULT_GROUP if not sub.groups else groups[0]['name']}")
    dns = config.setdefault("dns", {})
    if isinstance(dns, dict) and isinstance(filters := dns.setdefault("fake-ip-filter", []), list):
        dns["fake-ip-filter"] = list(dict.fromkeys([*filters, *(f"*.{domain}" for domain in domains)]))
    return yaml.safe_dump(config, allow_unicode=True, sort_keys=False, width=120).encode(), "text/yaml; charset=utf-8"


def _render_singbox(sub: Subscription, campus: dict[str, Any], campus_rules: list[dict[str, Any]]) -> tuple[bytes, str]:
    config = copy.deepcopy(sub.config) if sub.source_kind == "sing-box" else {"log": {"level": "info"}}
    config.pop("outbounds", None)
    outbounds = [_singbox_node(node) for node in sub.nodes]
    groups = copy.deepcopy(sub.groups) if sub.groups else _default_groups(sub.nodes)
    for group in [*groups, {"name": CAMPUS_GROUP, "type": "select", "proxies": [CAMPUS_NODE]}]:
        targets = [{"DIRECT": "direct", "REJECT": "block"}.get(name, name) for name in group.get("proxies", [])]
        outbound: dict[str, Any] = {"tag": group["name"], "type": "selector" if group.get("type") == "select" else "urltest", "outbounds": targets}
        if group.get("url"):
            outbound["url"] = group["url"]
        if group.get("interval"):
            outbound["interval"] = f"{group['interval']}s"
        outbounds.append(outbound)
    outbounds.append(_singbox_node(campus))
    if sub.source_kind == "sing-box":
        outbounds.extend(copy.deepcopy(raw) for raw in sub.config.get("outbounds", []) if isinstance(raw, dict) and raw.get("type") in ("direct", "block", "dns"))
    tags = {raw.get("tag") for raw in outbounds}
    if "direct" not in tags:
        outbounds.append({"type": "direct", "tag": "direct"})
    if "block" not in tags:
        outbounds.append({"type": "block", "tag": "block"})
    config["outbounds"] = outbounds
    route = config.setdefault("route", {})
    if not isinstance(route, dict):
        route = {}
        config["route"] = route
    original_rules = copy.deepcopy((sub.config.get("route") or {}).get("rules") or []) if sub.source_kind == "sing-box" else _clash_rules_to_singbox(sub.rules)
    route["rules"] = campus_rules + original_rules
    route["final"] = route.get("final") or (groups[0]["name"] if groups else DEFAULT_GROUP)
    route["auto_detect_interface"] = True
    return json.dumps(config, ensure_ascii=False, indent=2).encode(), "application/json; charset=utf-8"


def render_subscription(sub: Subscription, target: str, device: DeviceProfile, domains: list[str], cidrs: list[str]) -> tuple[bytes, str]:
    if target not in TARGETS:
        raise FormatError("目标核心必须是 mihomo、clash 或 sing-box")
    campus = campus_node(device)
    campus_clash_rules, campus_singbox_rules = _campus_rules(device, domains, cidrs)
    if target in ("mihomo", "clash"):
        return _render_clash(sub, target, campus, campus_clash_rules, domains)
    return _render_singbox(sub, campus, campus_singbox_rules)


def _clash_rules_to_singbox(rules: list[str]) -> list[dict[str, Any]]:
    result = []
    for rule in rules:
        pieces = rule.split(",")
        if len(pieces) < 3:
            continue
        kind, value, target = pieces[0], pieces[1], pieces[2]
        raw: dict[str, Any] = {}
        if kind == "DOMAIN-SUFFIX":
            raw["domain_suffix"] = [value]
        elif kind == "DOMAIN":
            raw["domain"] = [value]
        elif kind == "DOMAIN-KEYWORD":
            raw["domain_keyword"] = [value]
        elif kind in ("IP-CIDR", "IP-CIDR6"):
            raw["ip_cidr"] = [value]
        elif kind == "GEOIP":
            raw["geoip"] = [value.lower()]
        elif kind == "MATCH":
            continue
        else:
            # 无法无损表达的规则不应悄悄改变语义。
            raise FormatError(f"原订阅规则 {kind} 暂不能转换为 sing-box")
        raw["outbound"] = {"DIRECT": "direct", "REJECT": "block"}.get(target, target)
        result.append(raw)
    return result
