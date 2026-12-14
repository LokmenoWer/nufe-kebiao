import base64
import json
import zipfile
from io import BytesIO

import pytest
import yaml
from fastapi import Response
from fastapi.testclient import TestClient

from app import crypto, db, proxy_subscription, vpn
from app.main import app
from app.security import create_session

NOW = 1_800_000_000.0


@pytest.fixture(autouse=True)
def valid_school_vpn(monkeypatch):
    monkeypatch.setattr(vpn, "validate_twfid", lambda _twfid: None)


SOURCE = """proxies:
  - {name: demo, type: ss, server: example.com, port: 443, cipher: aes-128-gcm, password: pw}
proxy-groups:
  - {name: 节点选择, type: select, proxies: [demo]}
rules:
  - MATCH,节点选择
"""


@pytest.fixture()
def uid():
    db.init()
    with db.tx() as c:
        c.execute("DELETE FROM users")
        uid = c.execute("INSERT INTO users(student_id,created_at) VALUES('2120250000',?)", (NOW,)).lastrowid
        cookies = [{"name": "TWFID", "value": "authorized-session", "domain": vpn.VPN_HOST,
                    "path": "/", "secure": True, "expires": None}]
        c.execute("UPDATE users SET enc_webvpn_cookies=?,webvpn_enabled=1 WHERE id=?",
                  (crypto.encrypt_json(cookies, "webvpn_cookies", uid), uid))
    return uid


def _create(uid, monkeypatch, platform="linux-amd64"):
    monkeypatch.setattr(proxy_subscription, "download", lambda _url: SOURCE.encode())
    return proxy_subscription.create(uid, "https://provider.example/sub?token=secret", "mihomo", platform)


def _token(url):
    return url.split("/proxy-sub/", 1)[1].split("?", 1)[0]


def test_local_pair_heartbeat_and_render(uid, monkeypatch):
    created = _create(uid, monkeypatch)
    paired = proxy_subscription.redeem(created["pair_code"], "linux-amd64")
    assert paired["twfid"] == "authorized-session"
    assert paired["socks_host"] == "127.0.0.1"
    assert proxy_subscription.heartbeat(paired["device_token"], paired["socks_port"], ["8.8.8.8"])["active"]
    content, media_type = proxy_subscription.render(_token(created["subscription_url"]), "mihomo")
    assert "yaml" in media_type
    config = yaml.safe_load(content)
    assert config["proxies"][0]["name"] == "demo"
    campus = config["proxies"][-1]
    assert campus["server"] == "127.0.0.1" and campus["password"] == paired["socks_password"]
    assert config["rules"][0] == "DOMAIN-SUFFIX,vpn.nufe.edu.cn,DIRECT"
    assert "IP-CIDR,8.8.8.8/32,DIRECT,no-resolve" in config["rules"]
    assert "DOMAIN-SUFFIX,nufe.edu.cn,校园网" in config["rules"]
    assert "DOMAIN-SUFFIX,cnki.net,校园网" in config["rules"]
    assert "DOMAIN-SUFFIX,webofscience.com,校园网" in config["rules"]
    assert config["rules"].index("DOMAIN-SUFFIX,cnki.net,校园网") < config["rules"].index("MATCH,节点选择")
    assert config["rules"][-1] == "MATCH,节点选择"
    with pytest.raises(proxy_subscription.ProxySubscriptionError, match="已过期或已使用"):
        proxy_subscription.redeem(created["pair_code"], "linux-amd64")


def test_expired_school_session_does_not_consume_pair_code(uid, monkeypatch):
    created = _create(uid, monkeypatch)

    def expired(_twfid):
        raise vpn.VpnError("学校 VPN 登录态已失效，请重新登录后再生成本机配对包", 409)

    monkeypatch.setattr(vpn, "validate_twfid", expired)
    with pytest.raises(proxy_subscription.ProxySubscriptionError, match="重新登录") as error:
        proxy_subscription.redeem(created["pair_code"], "linux-amd64")
    assert error.value.status == 409
    pairing = db.connect().execute("SELECT used_at FROM local_vpn_pairings WHERE code_hash=?",
                                   (proxy_subscription._hash(created["pair_code"]),)).fetchone()
    device = db.connect().execute("SELECT status FROM local_vpn_devices WHERE id=?",
                                  (created["device_id"],)).fetchone()
    assert pairing["used_at"] is None
    assert device["status"] == "pending"


def test_mihomo_normalizes_legacy_boolean_process_mode(uid, monkeypatch):
    monkeypatch.setattr(proxy_subscription, "download", lambda _url: (SOURCE + "find-process-mode: false\n").encode())
    created = proxy_subscription.create(uid, "https://provider.example/sub", "mihomo", "linux-amd64")
    paired = proxy_subscription.redeem(created["pair_code"], "linux-amd64")
    proxy_subscription.heartbeat(paired["device_token"], paired["socks_port"], [])
    content, _media_type = proxy_subscription.render(_token(created["subscription_url"]), "mihomo")
    assert yaml.safe_load(content)["find-process-mode"] == "off"


def test_server_mode_pauses_local_device(uid, monkeypatch):
    created = _create(uid, monkeypatch)
    paired = proxy_subscription.redeem(created["pair_code"], "linux-amd64")
    assert vpn.snapshot(uid)["mode"] == "local"
    vpn.set_enabled(uid, True)
    assert vpn.snapshot(uid)["mode"] == "server"
    assert proxy_subscription.heartbeat(paired["device_token"], 17890, [])["active"] is False
    with pytest.raises(proxy_subscription.ProxySubscriptionError, match="未在线"):
        proxy_subscription.render(_token(created["subscription_url"]), None)


def test_rotation_invalidates_old_link(uid, monkeypatch):
    created = _create(uid, monkeypatch)
    paired = proxy_subscription.redeem(created["pair_code"], "linux-amd64")
    proxy_subscription.heartbeat(paired["device_token"], 17890, [])
    rotated = proxy_subscription.rotate(uid, created["device_id"])
    with pytest.raises(proxy_subscription.ProxySubscriptionError, match="停用"):
        proxy_subscription.render(_token(created["subscription_url"]), None)
    assert proxy_subscription.render(_token(rotated["subscription_url"]), None)[0]


def test_subscription_downloader_rejects_private_address():
    with pytest.raises(proxy_subscription.ProxySubscriptionError, match="本机或内网"):
        proxy_subscription._public_addresses("127.0.0.1", 443)


def test_share_subscription_to_singbox(uid, monkeypatch):
    raw = "ss://" + base64.urlsafe_b64encode(b"aes-128-gcm:pw@example.com:443").decode().rstrip("=") + "#demo"
    monkeypatch.setattr(proxy_subscription, "download", lambda _url: raw.encode())
    created = proxy_subscription.create(uid, "https://provider.example/sub", "sing-box", "android")
    paired = proxy_subscription.redeem(created["pair_code"], "android")
    proxy_subscription.heartbeat(paired["device_token"], 17890, [])
    content, media_type = proxy_subscription.render(_token(created["subscription_url"]), "sing-box")
    assert "json" in media_type
    config = json.loads(content)
    assert config["outbounds"][0]["type"] == "ss"
    assert config["outbounds"][-3]["type"] == "socks"
    assert config["route"]["rules"][0]["outbound"] == "direct"


def test_web_api_requires_csrf_and_redacts_source(uid, monkeypatch):
    monkeypatch.setattr(proxy_subscription, "download", lambda _url: SOURCE.encode())
    client = TestClient(app)
    response = Response()
    csrf = create_session(response, uid, keep_login=False)
    cookie = response.headers["set-cookie"].split(";", 1)[0]
    name, value = cookie.split("=", 1)
    client.cookies.set(name, value)
    body = {"source_url": "https://provider.example/sub?token=secret", "target": "mihomo", "platform": "linux-amd64"}
    assert client.post("/api/proxy-subscription", json=body, headers={"Origin": "http://testserver"}).status_code == 403
    headers = {"Origin": "http://testserver", "X-CSRF-Token": csrf}
    created_response = client.post("/api/proxy-subscription", json=body, headers=headers)
    assert created_response.status_code == 200
    created = created_response.json()
    assert "provider.example" not in created_response.text and "secret" not in created_response.text
    paired_response = client.post("/local-vpn/pair", json={"code": created["pair_code"], "platform": "linux-amd64"})
    assert paired_response.status_code == 200
    paired = paired_response.json()
    heartbeat = client.post("/local-vpn/heartbeat", json={"port": 17890, "server_ips": []},
                            headers={"Authorization": f"Bearer {paired['device_token']}"})
    assert heartbeat.json()["active"] is True
    path = created["subscription_url"].removeprefix("http://testserver")
    downloaded = client.get(path)
    assert downloaded.status_code == 200
    assert yaml.safe_load(downloaded.content)["proxies"][-1]["server"] == "127.0.0.1"


def test_pair_package_contains_executables_and_one_time_code(uid, monkeypatch, tmp_path):
    created = _create(uid, monkeypatch)
    directory = tmp_path / "vendor" / "localvpn" / "linux-amd64"
    directory.mkdir(parents=True)
    (directory / "localvpn").write_bytes(b"local-binary")
    (directory / "zju-connect").write_bytes(b"connector-binary")
    monkeypatch.setattr(proxy_subscription, "ROOT", tmp_path)
    raw = proxy_subscription.package(created["pair_code"], "linux-amd64")
    with zipfile.ZipFile(BytesIO(raw)) as archive:
        assert archive.read("localvpn") == b"local-binary"
        assert archive.read("zju-connect") == b"connector-binary"
        pair = json.loads(archive.read("pair.json"))
        assert pair["code"] == created["pair_code"]
        assert pair["platform"] == "linux-amd64"
