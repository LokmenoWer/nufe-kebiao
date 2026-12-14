import json
import sys
import threading
from pathlib import Path

import pytest
import requests
from cryptography.hazmat.primitives.asymmetric import padding, rsa
from fastapi import Response
from fastapi.testclient import TestClient

from app import course_selection as cs
from app import crypto, db, main, service, vpn, vpn_tunnel
from app.main import app
from app.security import create_session

NOW = 1_800_000_000.0


@pytest.fixture()
def uid():
    db.init()
    vpn._pending.clear()
    vpn_tunnel.stop_all()
    with db.tx() as c:
        c.execute("DELETE FROM users")
        uid = c.execute("INSERT INTO users(student_id,created_at) VALUES('2120250000',?)", (NOW,)).lastrowid
        school = [{"name": "SESSION", "value": "jw-old", "domain": "jwxt.nufe.edu.cn",
                   "path": "/student", "secure": True, "expires": None}]
        c.execute("UPDATE users SET enc_cookies=? WHERE id=?", (crypto.encrypt_json(school, "cookies", uid), uid))
        return uid


@pytest.fixture()
def tunnel_ok(monkeypatch):
    calls = []
    monkeypatch.setattr(vpn.vpn_tunnel, "start", lambda uid, twfid: calls.append((uid, twfid)))
    return calls


def _set_vpn_session(uid, enabled=True):
    cookies = [{"name": "TWFID", "value": "authorized-session", "domain": vpn.VPN_HOST,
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


def test_tunnel_session_uses_local_proxy():
    session = vpn_tunnel.TunnelSession("http://127.0.0.1:19081")
    assert session.via_vpn is True
    assert session.proxies["http"] == "http://127.0.0.1:19081"
    assert session.proxies["https"] == "http://127.0.0.1:19081"


class _FakeProcess:
    def __init__(self):
        self.stopped = False

    def poll(self):
        return 0 if self.stopped else None

    def terminate(self):
        self.stopped = True

    def kill(self):
        self.stopped = True

    def wait(self, timeout=None):
        return 0


def test_twfid_validation_recognizes_real_school_error(monkeypatch):
    class FakeSession:
        def __init__(self):
            self.headers = {}
            self.cookies = requests.cookies.RequestsCookieJar()
            self.payload = b""

        def get(self, *_args, **_kwargs):
            response = requests.Response()
            response.status_code = 200
            response._content = self.payload
            return response

    session = FakeSession()
    monkeypatch.setattr(vpn, "PoliteSession", lambda: session)
    session.payload = (b'<?xml version="1.0"?><Auth><Message><![CDATA[unexpected user service]]></Message>'
                       b'<ErrorCode>20026</ErrorCode></Auth>')
    with pytest.raises(vpn.VpnError, match="重新登录") as error:
        vpn.validate_twfid("expired-session")
    assert error.value.status == 409
    session.payload = b'<?xml version="1.0"?><Resource><Rcs></Rcs><Dns dnsserver="1.1.1.1"></Dns></Resource>'
    vpn.validate_twfid("authorized-session")


def test_connector_enables_http_keepalive(uid, monkeypatch):
    captured = {}
    monkeypatch.setattr(vpn_tunnel, "CONNECTOR", Path(sys.executable))
    monkeypatch.setattr(vpn_tunnel, "_free_port", iter([19081, 19082]).__next__)
    monkeypatch.setattr(vpn_tunnel, "_wait_port", lambda port, process: None)
    monkeypatch.setattr(vpn_tunnel, "db_now", lambda: NOW)

    def popen(args, **kwargs):
        captured.update(args=args, kwargs=kwargs)
        return _FakeProcess()

    monkeypatch.setattr(vpn_tunnel.subprocess, "Popen", popen)
    vpn_tunnel._start(uid, "authorized-session")
    args = captured["args"]
    index = args.index("-keep-alive-url")
    assert args[index + 1] == "https://jwxt.nufe.edu.cn/student/login"
    assert captured["kwargs"]["stdout"] == vpn_tunnel.subprocess.DEVNULL


def test_concurrent_cold_start_builds_only_one_tunnel(uid, monkeypatch):
    created = []
    create_lock = threading.Lock()
    second_started = threading.Event()
    ready = threading.Barrier(3)

    def fake_start(user_id, twfid):
        with create_lock:
            created.append((user_id, twfid))
            if len(created) == 2:
                second_started.set()
        second_started.wait(0.1)
        return vpn_tunnel.Tunnel(user_id, _FakeProcess(), 19081, vpn_tunnel._twfid_hash(twfid), NOW, NOW)

    class FakeSession:
        @staticmethod
        def get(*_args, **_kwargs):
            return type("Reply", (), {"status_code": 200})()

    monkeypatch.setattr(vpn_tunnel, "_start", fake_start)
    monkeypatch.setattr(vpn_tunnel, "_session", lambda tunnel: FakeSession())
    errors = []

    def open_tunnel():
        ready.wait()
        try:
            vpn_tunnel.session(uid, "authorized-session")
        except Exception as error:
            errors.append(error)

    threads = [threading.Thread(target=open_tunnel) for _ in range(2)]
    for thread in threads:
        thread.start()
    ready.wait()
    for thread in threads:
        thread.join(timeout=2)
    assert not errors
    assert created == [(uid, "authorized-session")]
    vpn_tunnel.stop(uid)


def test_academic_vpn_failure_returns_actionable_error(uid, monkeypatch):
    client, _headers = _web_client(uid)
    _set_vpn_session(uid)
    monkeypatch.setattr(vpn_tunnel, "session", lambda *_args: (_ for _ in ()).throw(
        vpn_tunnel.TunnelError("tunnel expired")))
    response = client.get("/api/exams")
    assert response.status_code == 409
    assert "重新登录 VPN" in response.json()["detail"]


def test_login_encrypts_password_and_stores_only_vpn_cookies(uid, monkeypatch, tunnel_ok):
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

    monkeypatch.setattr(vpn, "PoliteSession", FakeSession)
    result = vpn.login(uid, "2120250000", "vpn-secret")
    assert result["enabled"] is True and result["logged_in"] is True
    form = next(call[2]["data"] for call in calls if call[0] == "POST")
    assert "vpn-secret" not in json.dumps(form)
    clear = private.decrypt(bytes.fromhex(form["svpn_password"]), padding.PKCS1v15())
    assert clear == b"vpn-secret_csrf"
    stored = db.connect().execute("SELECT enc_webvpn_cookies FROM users WHERE id=?", (uid,)).fetchone()[0]
    cookies = crypto.decrypt_json(stored, "webvpn_cookies", uid)
    assert [(c["name"], c["value"]) for c in cookies] == [("TWFID", "authorized")]
    assert b"vpn-secret" not in Path(db.DB_PATH).read_bytes()
    assert tunnel_ok == [(uid, "authorized")]


def test_sms_challenge_can_complete_without_storing_password(uid, monkeypatch, tunnel_ok):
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

    monkeypatch.setattr(vpn, "PoliteSession", FakeSession)
    result = vpn.login(uid, "2120250000", "vpn-secret")
    assert result["need"] == "sms" and result["phone"] == "138****0000"
    flow_id = result["flow_id"]
    assert vpn._pending[flow_id].sms_sends == 1
    with pytest.raises(vpn.VpnError, match="过期"):
        vpn.verify_sms(uid + 1, flow_id, "067525")
    assert vpn.verify_sms(uid, flow_id, "067525")["logged_in"] is True
    assert flow_id not in vpn._pending
    stored = db.connect().execute("SELECT enc_webvpn_cookies FROM users WHERE id=?", (uid,)).fetchone()[0]
    cookies = crypto.decrypt_json(stored, "webvpn_cookies", uid)
    assert [c["value"] for c in cookies if c["name"] == "TWFID"] == ["authorized"]
    assert b"vpn-secret" not in Path(db.DB_PATH).read_bytes()
    assert tunnel_ok == [(uid, "authorized")]


def test_login_rejects_other_account_and_does_not_replace_session(uid, monkeypatch):
    _set_vpn_session(uid)
    monkeypatch.setattr(vpn, "PoliteSession", lambda: pytest.fail("不应访问 VPN"), raising=True)
    with pytest.raises(vpn.VpnError, match="学号一致"):
        vpn.login(uid, "someone-else", "pw")
    assert vpn.snapshot(uid)["enabled"] is True


def test_selection_session_uses_vpn_and_saves_cookies_separately(uid, monkeypatch):
    _set_vpn_session(uid)
    proxied = vpn_tunnel.TunnelSession("http://127.0.0.1:19081")
    monkeypatch.setattr(vpn_tunnel, "session", lambda _uid, twfid: proxied if twfid == "authorized-session" else None)
    session = cs._session(uid)
    assert vpn.vpn_session(session) is True
    session.cookies.set("SESSION", "jw-new", domain="jwxt.nufe.edu.cn", path="/student", secure=True)
    cs._save_session(uid, session)
    row = db.connect().execute("SELECT enc_cookies,enc_webvpn_cookies FROM users WHERE id=?", (uid,)).fetchone()
    school = crypto.decrypt_json(row["enc_cookies"], "cookies", uid)
    gateway = crypto.decrypt_json(row["enc_webvpn_cookies"], "webvpn_cookies", uid)
    assert [c["name"] for c in school] == ["SESSION"]
    assert any(c["name"] == "TWFID" and c["value"] == "authorized-session" for c in gateway)


def test_daily_refresh_uses_vpn_tunnel(uid, monkeypatch):
    _set_vpn_session(uid)
    proxied = vpn_tunnel.TunnelSession("http://127.0.0.1:19081")
    monkeypatch.setattr(vpn_tunnel, "session", lambda _uid, twfid: proxied if twfid == "authorized-session" else None)
    seen = {}

    def fetch(session, semester_id=None, page_html=None):
        seen["vpn"] = vpn.vpn_session(session)
        seen["has_school_cookie"] = any(c.name == "SESSION" for c in session.cookies)
        return {"person_id": 1, "semester_id": 161, "semester_name": "2026-2027-1",
                "current_semester_id": 161, "semesters": [{"id": 161, "name": "2026-2027-1"}],
                "semester_detail": None, "student": {"name": "测试", "code": "2120250000"},
                "activities": []}

    monkeypatch.setattr(service.jwxt, "fetch_timetable", fetch)
    result = service.refresh_user(uid, "manual")
    assert result["ok"] is True
    assert seen == {"vpn": True, "has_school_cookie": True}


def test_vpn_unavailable_pauses_refresh_until_relogin(uid, monkeypatch):
    _set_vpn_session(uid)
    monkeypatch.setattr(vpn_tunnel, "session", lambda *_args: (_ for _ in ()).throw(
        vpn_tunnel.TunnelError("tunnel expired")))
    result = service.refresh_user(uid, "manual")
    assert result["ok"] is False and result["status"] == "needs_rebind"
    assert "VPN" in result["message"]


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
    monkeypatch.setattr(cs, "_session", lambda _uid: (_ for _ in ()).throw(vpn.VpnError("VPN 登录态已失效", 409)))
    row = db.connect().execute("SELECT * FROM selection_plans WHERE id=?", (plan_id,)).fetchone()
    cs._execute(row)
    fresh = db.connect().execute("SELECT status,last_error FROM selection_plans WHERE id=?", (plan_id,)).fetchone()
    assert fresh["status"] == "failed" and "VPN" in fresh["last_error"]


def test_webvpn_api_auth_csrf_preference_and_disconnect(uid, monkeypatch):
    client, headers = _web_client(uid)
    assert client.get("/api/webvpn").json()["logged_in"] is False
    assert client.post("/api/webvpn/login", headers={"Origin": "http://testserver"},
                       json={"username": "2120250000", "password": "pw"}).status_code == 403
    monkeypatch.setattr(main.vpn, "login", lambda uid, username, password: {
        "enabled": True, "logged_in": True, "student_id": username, "updated_at": NOW,
        "official_url": vpn.OFFICIAL_URL,
    })
    result = client.post("/api/webvpn/login", headers=headers,
                         json={"username": "2120250000", "password": "pw"})
    assert result.status_code == 200 and result.json()["enabled"] is True
    _set_vpn_session(uid)
    assert client.post("/api/webvpn/preference", headers=headers, json={"enabled": False}).json()["enabled"] is False
    monkeypatch.setattr(main.vpn, "disconnect", lambda uid: None)
    assert client.post("/api/webvpn/disconnect", headers=headers).json()["ok"] is True


def test_disconnect_clears_session_even_if_school_is_unreachable(uid, monkeypatch):
    _set_vpn_session(uid)

    class BrokenSession:
        def __init__(self):
            self.cookies = requests.cookies.RequestsCookieJar()

        @staticmethod
        def post(_url):
            raise requests.ConnectionError("down")

    monkeypatch.setattr(vpn, "PoliteSession", BrokenSession)
    vpn.disconnect(uid)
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
