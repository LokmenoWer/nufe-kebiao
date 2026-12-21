"""Token and user metadata repository helpers extracted from route handlers."""
from __future__ import annotations

import logging
import secrets
import sqlite3
from typing import Any

from fastapi import HTTPException, Request

from .. import config, crypto, db, mobile_devices

log = logging.getLogger("kebiao.tokens")


def resolve_bearer_token(token: str, request: Request | None = None) -> str:
    if request is not None and token == "me":  # noqa: S105 - route sentinel, not a secret
        auth = request.headers.get("authorization", "")
        if auth.lower().startswith("bearer "):
            return auth[7:].strip()
        hdr = request.headers.get("x-widget-token", "").strip()
        if hdr:
            return hdr
    return token


def ics_url(uid: int, row: sqlite3.Row | None = None) -> str | None:
    if row is None:
        row = db.connect().execute("SELECT enc_ics_token FROM users WHERE id=?", (uid,)).fetchone()
    if not row or not row["enc_ics_token"]:
        return None
    try:
        token = crypto.decrypt(row["enc_ics_token"], "ics", uid).decode()
    except (crypto.CryptoError, UnicodeDecodeError):
        log.warning("user %s: ics token cannot be decrypted", uid)
        return None
    return f"{config.PUBLIC_BASE_URL}/ics/{token}.ics"


def widget_token(uid: int, row: sqlite3.Row | None = None) -> str | None:
    if row is None:
        row = db.connect().execute("SELECT enc_widget_token FROM users WHERE id=?", (uid,)).fetchone()
    if not row or not row["enc_widget_token"]:
        return None
    try:
        return crypto.decrypt(row["enc_widget_token"], "widget", uid).decode()
    except (crypto.CryptoError, UnicodeDecodeError):
        log.warning("user %s: widget token cannot be decrypted", uid)
        return None


def widget_links(token: str | None) -> dict[str, str | None]:
    """Same token exposed via /widget/ (iOS Scriptable) and /mobile/ (Android App)."""
    base = config.PUBLIC_BASE_URL
    return {
        "widget_url": f"{base}/widget/{token}.json" if token else None,
        "mobile_url": f"{base}/mobile/{token}.json" if token else None,
    }


def ensure_ics_token(uid: int) -> str | None:
    """Return existing ICS subscription URL or generate one atomically."""
    url = ics_url(uid)
    if url:
        return url
    token = secrets.token_urlsafe(24)
    with db.tx() as c:
        c.execute(
            "UPDATE users SET ics_token_hash=?, enc_ics_token=? WHERE id=? AND enc_ics_token IS NULL",
            (crypto.token_hash(token), crypto.encrypt(token.encode(), "ics", uid), uid),
        )
    return ics_url(uid)


def rotate_ics_token(uid: int) -> str:
    token = secrets.token_urlsafe(24)
    with db.tx() as c:
        if not c.execute("SELECT 1 FROM users WHERE id=?", (uid,)).fetchone():
            raise HTTPException(401, "会话已失效")
        c.execute(
            "UPDATE users SET ics_token_hash=?, enc_ics_token=? WHERE id=?",
            (crypto.token_hash(token), crypto.encrypt(token.encode(), "ics", uid), uid),
        )
    return f"{config.PUBLIC_BASE_URL}/ics/{token}.ics"


def disable_ics_token(uid: int) -> None:
    with db.tx() as c:
        c.execute("UPDATE users SET ics_token_hash=NULL, enc_ics_token=NULL WHERE id=?", (uid,))


def ensure_widget_token(uid: int) -> str:
    """Return existing widget/mobile token or generate one atomically."""
    token = widget_token(uid)
    if token:
        return token
    token = secrets.token_urlsafe(24)
    with db.tx() as c:
        c.execute(
            "UPDATE users SET widget_token_hash=?, enc_widget_token=? WHERE id=? AND enc_widget_token IS NULL",
            (crypto.token_hash(token), crypto.encrypt(token.encode(), "widget", uid), uid),
        )
    return widget_token(uid) or token


def rotate_widget_token(uid: int) -> str:
    token = secrets.token_urlsafe(24)
    with db.tx() as c:
        if not c.execute("SELECT 1 FROM users WHERE id=?", (uid,)).fetchone():
            raise HTTPException(401, "会话已失效")
        c.execute(
            "UPDATE users SET widget_token_hash=?, enc_widget_token=? WHERE id=?",
            (crypto.token_hash(token), crypto.encrypt(token.encode(), "widget", uid), uid),
        )
        mobile_devices.clear(c, uid)
    return token


def disable_widget_token(uid: int) -> None:
    with db.tx() as c:
        c.execute("UPDATE users SET widget_token_hash=NULL, enc_widget_token=NULL WHERE id=?", (uid,))
        mobile_devices.clear(c, uid)


def widget_fetch_enabled(uid: int) -> bool:
    row = db.connect().execute("SELECT widget_fetch FROM users WHERE id=?", (uid,)).fetchone()
    return bool(row and row["widget_fetch"])


def widget_user(token: str, request: Request | None = None) -> sqlite3.Row:
    resolved = resolve_bearer_token(token, request)
    if not resolved or len(resolved) > 128:
        raise HTTPException(404)
    user = db.connect().execute(
        "SELECT id, status FROM users WHERE widget_token_hash=?",
        (crypto.token_hash(resolved),),
    ).fetchone()
    if not user:
        raise HTTPException(404)
    return user


def ics_user(token: str) -> sqlite3.Row:
    if not token or len(token) > 128:
        raise HTTPException(404)
    user = db.connect().execute(
        "SELECT id, student_id FROM users WHERE ics_token_hash=?",
        (crypto.token_hash(token),),
    ).fetchone()
    if not user:
        raise HTTPException(404)
    return user


def get_user_status(uid: int) -> sqlite3.Row | None:
    return db.connect().execute("SELECT id, status FROM users WHERE id=?", (uid,)).fetchone()


def get_user_basic(uid: int) -> sqlite3.Row | None:
    return db.connect().execute("SELECT student_id, name FROM users WHERE id=?", (uid,)).fetchone()


def get_user_student_id(uid: int) -> str | None:
    row = db.connect().execute("SELECT student_id FROM users WHERE id=?", (uid,)).fetchone()
    return str(row["student_id"]) if row else None


def get_user_refresh_log(uid: int, limit: int = 20) -> list[dict[str, Any]]:
    rows = db.connect().execute(
        "SELECT at, trigger, ok, message FROM refresh_log WHERE user_id=? ORDER BY at DESC LIMIT ?",
        (uid, limit),
    ).fetchall()
    return [dict(r) for r in rows]


def get_user_me_extra(uid: int, signal_cols: str) -> sqlite3.Row | None:
    return db.connect().execute(
        f"SELECT status, next_refresh_at, enc_ics_token, enc_widget_token, widget_fetch, "  # noqa: S608 - constant column list
        f"{signal_cols} FROM users WHERE id=?",
        (uid,),
    ).fetchone()


def get_mobile_hosting_info(uid: int) -> sqlite3.Row | None:
    return db.connect().execute(
        "SELECT cred_mode, enc_cookies IS NOT NULL AS hosted, last_success_at FROM users WHERE id=?",
        (uid,),
    ).fetchone()
