"""Encrypted per-user academic assistant cache helpers."""
from __future__ import annotations

from collections.abc import Callable
from typing import Any

from .. import crypto, db, jwxt
from ..core.errors import AppError

CACHE_KINDS = frozenset({
    "exams", "grades", "notices", "program", "lessons", "other_exams", "semester_ranges",
    "textbooks", "student_info", "room_options", "adminclasses", "adminclass_timetable",
})


class AcademicError(AppError):
    default_status = 502

    def __init__(self, message: str, status: int = 502) -> None:
        super().__init__(message, status=status)


def cache_get(uid: int, kind: str, key: str = "default") -> dict[str, Any] | None:
    if kind not in CACHE_KINDS:
        raise ValueError("unknown academic cache kind")
    row = db.connect().execute(
        "SELECT data_json, fetched_at FROM academic_cache WHERE user_id=? AND kind=? AND cache_key=?",
        (uid, kind, key),
    ).fetchone()
    if not row:
        return None
    try:
        value = crypto.decrypt_json(row["data_json"], "academic", uid)
    except (crypto.CryptoError, TypeError, ValueError):
        return None
    if not isinstance(value, dict):
        return None
    value["fetched_at"] = row["fetched_at"]
    return value


def cache_set(uid: int, kind: str, key: str, value: dict[str, Any]) -> dict[str, Any]:
    if kind not in CACHE_KINDS:
        raise ValueError("unknown academic cache kind")
    now = db.now()
    raw = crypto.encrypt_json(value, "academic", uid)
    with db.tx() as c:
        c.execute(
            """INSERT INTO academic_cache(user_id, kind, cache_key, data_json, fetched_at)
               VALUES(?,?,?,?,?) ON CONFLICT(user_id, kind, cache_key) DO UPDATE SET
               data_json=excluded.data_json, fetched_at=excluded.fetched_at""",
            (uid, kind, key, raw, now),
        )
    return {**value, "fetched_at": now, "cached": False}


def cached_or_fetch(
    uid: int,
    kind: str,
    key: str,
    refresh: bool,
    loader: Callable[[], dict[str, Any]],
) -> dict[str, Any]:
    old = cache_get(uid, kind, key)
    if old is not None and not refresh:
        return {**old, "cached": True}
    try:
        return cache_set(uid, kind, key, loader())
    except (AcademicError, jwxt.SessionExpired):
        if old is not None:
            return {**old, "cached": True, "stale": True}
        raise
