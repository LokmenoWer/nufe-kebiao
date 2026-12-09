import json
from pathlib import Path

import pytest
import requests
from cryptography.hazmat.primitives.asymmetric import padding, rsa
from fastapi import Response
from fastapi.testclient import TestClient

from app import course_selection as cs
from app import crypto, db, main, webvpn
from app.main import app
from app.polite import load_cookies
from app.security import create_session

NOW = 1_800_000_000.0


@pytest.fixture()
def uid():
    db.init()
    webvpn._pending.clear()
    with db.tx() as c:
        c.execute("DELETE FROM users")
        uid = c.execute("INSERT INTO users(student_id,created_at) VALUES('2120250000',?)", (NOW,)).lastrowid
        school = [{"name": "SESSION", "value": "jw-old", "domain": "jwxt.nufe.edu.cn",
                   "path": "/student", "secure": True, "expires": None}]
        c.execute("UPDATE users SET enc_cookies=? WHERE id=?", (crypto.encrypt_json(school, "cookies", uid), uid))
        return uid


def _set_vpn_session(uid, enabled=True):
    cookies = [{"name": "TWFID", "value": "authorized-session", "domain": webvpn.VPN_HOST,
                "path": "/", "secure": True, "expires": None}]
    with db.tx() as c:
        c.execute("UPDATE users SET enc_webvpn_cookies=?,webvpn_enabled=?,webvpn_updated_at=? WHERE id=?",
                  (crypto.encrypt_json(cookies, "webvpn_cookies", uid), 1 if enabled else 0, NOW, uid))


def _web_client(uid):
    client = TestClient(app)
    response = Response()
    csrf = create_session(response, uid, keep_login=False)
    cookie = response.headers["set-cookie"].split(";", 1)[0]
    name, value = cookie.split("=", 1)
    client.cookies.set(name, value)
    headers = {"Origin": "http://testserver", "X-CSRF-Token": csrf}
    return client, headers


def test_proxy_url_preserves_query_and_rejects_other_hosts():
    url = cs.API_BASE + "/students?x=1&y=%20"
    assert webvpn.proxy_url(url) == (
        "https://vpn.nufe.edu.cn/web/1/https/0/jwxt.nufe.edu.cn/"
        "course-selection-api/api/v1/student/course-select/students?x=1&y=%20")
    for bad in ("https://example.com/a", "http://jwxt.nufe.edu.cn/a", "https://127.0.0.1/a"):
        with pytest.raises(webvpn.VpnError):
            webvpn.proxy_url(bad)


def test_webvpn_session_rewrites_url_and_merges_both_cookie_scopes(monkeypatch):
    session = webvpn.WebVpnSession()
    load_cookies(session, [
        {"name": "SESSION", "value": "jw-cookie", "domain": "jwxt.nufe.edu.cn", "path": "/student",
         "secure": True, "expires": None},
        {"name": "TWFID", "value": "vpn-cookie", "domain": webvpn.VPN_HOST, "path": "/",
         "secure": True, "expires": None},
    ])
    captured = {}

    def upstream(_self, request, **kwargs):
        captured["url"] = request.url
        captured["cookie"] = request.headers.get("Cookie")
        response = requests.Response()
        response.status_code = 200
        response.url = request.url
        response.request = request
        response.headers["Content-Type"] = "application/json"
        response._content = b'{"result":0,"data":[]}'
        response.history = []
        return response

    monkeypatch.setattr(type(session).__mro__[1], "send", upstream)
    response = session.get("https://jwxt.nufe.edu.cn/student/for-std/course-select")
    assert captured["url"].startswith("https://vpn.nufe.edu.cn/web/1/https/0/jwxt.nufe.edu.cn/")
    assert "SESSION=jw-cookie" in captured["cookie"] and "TWFID=vpn-cookie" in captured["cookie"]
    assert response.url == "https://jwxt.nufe.edu.cn/student/for-std/course-select"


def test_webvpn_login_page_or_gateway_403_requires_relogin(monkeypatch):
    for status, url in ((200, "https://vpn.nufe.edu.cn/portal/"),
                        (403, "https://vpn.nufe.edu.cn/web/1/https/0/jwxt.nufe.edu.cn/student")):
        def upstream(_self, request, _status=status, _url=url, **_kwargs):
            response = requests.Response()
            response.status_code = _status
            response.url = _url
            response.request = request
            response.headers["Content-Type"] = "text/html"
            response._content = b"login"
            response.history = []
            return response

        session = webvpn.WebVpnSession()
        monkeypatch.setattr(type(session).__mro__[1], "send", upstream)
        with pytest.raises(webvpn.VpnSessionExpired):
            session.get("https://jwxt.nufe.edu.cn/student")


def test_login_encrypts_password_and_stores_only_vpn_cookies(uid, monkeypatch):
    private = rsa.generate_private_key(public_exponent=65537, key_size=2048)
    public = private.public_key().public_numbers()
    calls = []

    class Reply:
        def __init__(self, text):
            self.content = text.encode()

        @staticmethod
        def raise_for_status():
            return None

    class FakeSession:
        def __init__(self):
            self.cookies = requests.cookies.RequestsCookieJar()
            self.headers = {}

        def get(self, url, **_kwargs):
            calls.append(("GET", url))
            if "login_auth" in url:
                return Reply(f"<Auth><TwfID>initial</TwfID><RSA_ENCRYPT_KEY>{public.n:X}</RSA_ENCRYPT_KEY>"
                             f"<RSA_ENCRYPT_EXP>{public.e}</RSA_ENCRYPT_EXP><CSRF_RAND_CODE>csrf</CSRF_RAND_CODE>"
                             "<RndImg>0</RndImg></Auth>")
            assert "timequery" in url
            return Reply("<Auth><ErrorCode>1</ErrorCode><data><![CDATA[3600]]></data></Auth>")

        def post(self, url, **kwargs):
            calls.append(("POST", url, kwargs))
            return Reply("<Auth><Result>1</Result><TwfID>authorized</TwfID></Auth>")

    monkeypatch.setattr(webvpn, "PoliteSession", FakeSession)
    result = webvpn.login(uid, "2120250000", "vpn-secret")
    assert result["enabled"] is True and result["logged_in"] is True
    form = next(call[2]["data"] for call in calls if call[0] == "POST")
    assert "vpn-secret" not in json.dumps(form)
    clear = private.decrypt(bytes.fromhex(form["svpn_password"]), padding.PKCS1v15())
    assert clear == b"vpn-secret_csrf"
    stored = db.connect().execute("SELECT enc_webvpn_cookies FROM users WHERE id=?", (uid,)).fetchone()[0]
    cookies = crypto.decrypt_json(stored, "webvpn_cookies", uid)
    assert [(c["name"], c["value"]) for c in cookies] == [("TWFID", "authorized")]
    assert b"vpn-secret" not in Path(db.DB_PATH).read_bytes()


def test_sms_challenge_can_complete_without_storing_password(uid, monkeypatch):
    private = rsa.generate_private_key(public_exponent=65537, key_size=2048)
    public = private.public_key().public_numbers()

    class Reply:
        def __init__(self, text, status=200):
            self.content = text.encode()
            self.status_code = status
            self.text = text

        def raise_for_status(self):
            if self.status_code >= 400:
                raise requests.HTTPError()

    class FakeSession:
        def __init__(self):
            self.cookies = requests.cookies.RequestsCookieJar()
            self.headers = {}

        def get(self, url, **_kwargs):
            if "login_auth" in url:
                return Reply(f"<Auth><TwfID>initial</TwfID><RSA_ENCRYPT_KEY>{public.n:X}</RSA_ENCRYPT_KEY>"
                             f"<RSA_ENCRYPT_EXP>{public.e}</RSA_ENCRYPT_EXP><CSRF_RAND_CODE>csrf</CSRF_RAND_CODE>"
                             "<RndImg>0</RndImg></Auth>")
            assert "timequery" in url
            return Reply("<Auth><ErrorCode>1</ErrorCode><data><![CDATA[3600]]></data></Auth>")

        def post(self, url, **kwargs):
            if "login_psw" in url:
                return Reply("<Auth><NextService>auth/sms</NextService><TwfID>pending</TwfID></Auth>")
            if "login_sms.csp" in url:
                return Reply("<Auth><Message>验证码已发送到您的手机 138****0000</Message></Auth>")
            assert "login_sms1" in url
            assert kwargs["data"] == {"svpn_inputsms": "067525"}
            return Reply("<Auth>Auth sms suc<TwfID>authorized</TwfID></Auth>")

    monkeypatch.setattr(webvpn, "PoliteSession", FakeSession)
    result = webvpn.login(uid, "2120250000", "vpn-secret")
    assert result["need"] == "sms" and result["phone"] == "138****0000"
    flow_id = result["flow_id"]
    assert webvpn._pending[flow_id].sms_sends == 1
    with pytest.raises(webvpn.VpnError, match="过期"):
        webvpn.verify_sms(uid + 1, flow_id, "067525")
    assert webvpn.verify_sms(uid, flow_id, "067525")["logged_in"] is True
    assert flow_id not in webvpn._pending
    stored = db.connect().execute("SELECT enc_webvpn_cookies FROM users WHERE id=?", (uid,)).fetchone()[0]
    cookies = crypto.decrypt_json(stored, "webvpn_cookies", uid)
    assert [c["value"] for c in cookies if c["name"] == "TWFID"] == ["authorized"]
    assert b"vpn-secret" not in Path(db.DB_PATH).read_bytes()


def test_login_rejects_other_account_and_does_not_replace_session(uid, monkeypatch):
    _set_vpn_session(uid)
    monkeypatch.setattr(webvpn, "PoliteSession", lambda: pytest.fail("不应访问 VPN"), raising=True)
    with pytest.raises(webvpn.VpnError, match="学号一致"):
        webvpn.login(uid, "someone-else", "pw")
    assert webvpn.snapshot(uid)["enabled"] is True


def test_selection_session_uses_vpn_and_saves_cookies_separately(uid):
    _set_vpn_session(uid)
    session = cs._session(uid)
    assert isinstance(session, webvpn.WebVpnSession)
    session.cookies.set("SESSION", "jw-new", domain="jwxt.nufe.edu.cn", path="/student", secure=True)
    cs._save_session(uid, session)
    row = db.connect().execute("SELECT enc_cookies,enc_webvpn_cookies FROM users WHERE id=?", (uid,)).fetchone()
    school = crypto.decrypt_json(row["enc_cookies"], "cookies", uid)
    gateway = crypto.decrypt_json(row["enc_webvpn_cookies"], "webvpn_cookies", uid)
    assert [c["name"] for c in school] == ["SESSION"]
    assert all(c["domain"] == webvpn.VPN_HOST for c in gateway)
    assert any(c["name"] == "TWFID" for c in gateway)


def test_selection_falls_back_to_direct_when_vpn_disabled(uid):
    _set_vpn_session(uid, enabled=False)
    session = cs._session(uid)
    assert type(session).__name__ == "PoliteSession"


def test_selection_background_preserves_vpn_error(uid, monkeypatch):
    with db.tx() as c:
        plan_id = c.execute("""INSERT INTO selection_plans(
            user_id,student_assoc,turn_id,semester_id,start_at,end_at,payload_json,status,attempts,created_at,updated_at)
            VALUES(?,1,2,3,?,?,?,'running',1,?,?)""",
            (uid, NOW - 10, NOW + 1000, crypto.encrypt_json({"lessons": []}, "selection_plan", uid), NOW, NOW),
        ).lastrowid
    monkeypatch.setattr(cs, "_session", lambda _uid: (_ for _ in ()).throw(webvpn.VpnSessionExpired()))
    row = db.connect().execute("SELECT * FROM selection_plans WHERE id=?", (plan_id,)).fetchone()
    cs._execute(row)
    fresh = db.connect().execute("SELECT status,last_error FROM selection_plans WHERE id=?", (plan_id,)).fetchone()
    assert fresh["status"] == "failed" and "VPN" in fresh["last_error"]


def test_webvpn_api_auth_csrf_preference_and_disconnect(uid, monkeypatch):
    client, headers = _web_client(uid)
    assert client.get("/api/webvpn").json()["logged_in"] is False
    assert client.post("/api/webvpn/login", headers={"Origin": "http://testserver"},
                       json={"username": "2120250000", "password": "pw"}).status_code == 403
    monkeypatch.setattr(main.webvpn, "login", lambda uid, username, password: {
        "enabled": True, "logged_in": True, "student_id": username, "updated_at": NOW,
        "official_url": webvpn.OFFICIAL_URL,
    })
    result = client.post("/api/webvpn/login", headers=headers,
                         json={"username": "2120250000", "password": "pw"})
    assert result.status_code == 200 and result.json()["enabled"] is True
    _set_vpn_session(uid)
    assert client.post("/api/webvpn/preference", headers=headers, json={"enabled": False}).json()["enabled"] is False
    monkeypatch.setattr(main.webvpn, "disconnect", lambda uid: None)
    assert client.post("/api/webvpn/disconnect", headers=headers).json()["ok"] is True


def test_disconnect_clears_session_even_if_school_is_unreachable(uid, monkeypatch):
    _set_vpn_session(uid)

    class BrokenSession:
        def __init__(self):
            self.cookies = requests.cookies.RequestsCookieJar()

        @staticmethod
        def post(_url):
            raise requests.ConnectionError("down")

    monkeypatch.setattr(webvpn, "PoliteSession", BrokenSession)
    webvpn.disconnect(uid)
    row = db.connect().execute(
        "SELECT enc_webvpn_cookies,webvpn_enabled,webvpn_updated_at FROM users WHERE id=?", (uid,)).fetchone()
    assert tuple(row) == (None, 0, None)


def test_vpn_entry_token_is_accepted():
    token = "a" * 100 + ".bbb.ccc"

    class Reply:
        url = cs.ENTRY_URL
        status_code = 200
        text = f"var url = 'https://vpn.nufe.edu.cn/web/1/https/0/jwxt.nufe.edu.cn/course-selection/?token={token}';"

        @staticmethod
        def raise_for_status():
            return None

    class FakeSession:
        @staticmethod
        def get(_url):
            return Reply()

    assert cs.entry_token(FakeSession()) == token
