import base64
import json

import pytest
import yaml

from app.proxy_formats import (
    CAMPUS_GROUP,
    DeviceProfile,
    parse_subscription,
    render_subscription,
)

DEVICE = DeviceProfile(17890, "campus", "secret", ["1.2.3.4"])


def test_multiline_base64_subscription():
    raw = "ss://" + base64.urlsafe_b64encode(b"aes-128-gcm:pw@example.com:443").decode().rstrip("=") + "#demo"
    encoded = base64.b64encode(raw.encode()).decode()
    wrapped = "\n".join(encoded[index:index + 20] for index in range(0, len(encoded), 20))
    subscription = parse_subscription(wrapped)
    assert subscription.nodes[0]["name"] == "demo"
    assert subscription.nodes[0]["server"] == "example.com"


def test_vless_reality_to_both_modern_targets():
    uri = ("vless://uuid@example.com:443?security=reality&sni=example.org&fp=chrome&pbk=public&sid=ab"
           "&type=ws&host=cdn.example.org&path=%2Fws#vless-demo")
    subscription = parse_subscription(uri)
    for target in ("mihomo", "sing-box"):
        content, _ = render_subscription(subscription, target, DEVICE, ["nufe.edu.cn"], [])
        if target == "mihomo":
            node = yaml.safe_load(content)["proxies"][0]
            assert node["reality-opts"]["public-key"] == "public"
            assert node["ws-opts"]["path"] == "/ws"
        else:
            node = json.loads(content)["outbounds"][0]
            assert node["tls"]["reality"]["public_key"] == "public"
            assert node["transport"]["type"] == "ws"


def test_vmess_json_subscription():
    raw = {"ps": "vmess-demo", "add": "example.com", "port": "443", "id": "uuid", "aid": "0",
           "net": "ws", "host": "cdn.example.com", "path": "/ws", "tls": "tls", "sni": "example.com"}
    subscription = parse_subscription("vmess://" + base64.b64encode(json.dumps(raw).encode()).decode())
    content, _ = render_subscription(subscription, "mihomo", DEVICE, [], [])
    node = yaml.safe_load(content)["proxies"][0]
    assert node["type"] == "vmess" and node["tls"] and node["ws-opts"]["headers"]["Host"] == "cdn.example.com"


def test_singbox_source_preserves_original_route_and_special_outbounds():
    source = {
        "outbounds": [
            {"tag": "demo", "type": "ss", "server": "example.com", "server_port": 443,
             "method": "aes-128-gcm", "password": "pw"},
            {"tag": "direct-custom", "type": "direct"},
        ],
        "route": {"rules": [{"type": "field", "action": "sniff"}], "final": "direct-custom"},
    }
    subscription = parse_subscription(json.dumps(source))
    content, _ = render_subscription(subscription, "sing-box", DEVICE, ["nufe.edu.cn"], [])
    config = json.loads(content)
    assert {"type": "field", "action": "sniff"} in config["route"]["rules"]
    assert config["route"]["final"] == "direct-custom"
    assert any(item.get("tag") == "direct-custom" for item in config["outbounds"])


def test_legacy_clash_rejects_modern_only_node():
    subscription = parse_subscription("hysteria2://pw@example.com:443#demo")
    with pytest.raises(Exception, match="旧版 Clash") as caught:
        render_subscription(subscription, "clash", DEVICE, [], [])
    assert type(caught.value).__name__ == "FormatError"


def test_campus_node_is_not_in_general_selector():
    subscription = parse_subscription("trojan://pw@example.com:443#demo")
    content, _ = render_subscription(subscription, "sing-box", DEVICE, ["nufe.edu.cn"], [])
    config = json.loads(content)
    general = next(item for item in config["outbounds"] if item["tag"] == "节点选择")
    campus = next(item for item in config["outbounds"] if item["tag"] == CAMPUS_GROUP)
    assert general["outbounds"] == ["demo", "direct"]
    assert campus["outbounds"] == ["校园网（本机）"]


def test_unknown_singbox_rule_conversion_is_explicit():
    subscription = parse_subscription("trojan://pw@example.com:443#demo")
    subscription.rules = ["RULE-SET,my-rules,demo"]
    with pytest.raises(Exception, match="RULE-SET") as caught:
        render_subscription(subscription, "sing-box", DEVICE, [], [])
    assert type(caught.value).__name__ == "FormatError"
