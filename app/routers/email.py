"""Email notification verification and preference routes."""
from __future__ import annotations

from collections.abc import Callable
from typing import Any, TypeVar

from fastapi import APIRouter, Depends, HTTPException, Request

from .. import notify
from ..core import http
from ..schemas.email import EmailCodeIn, EmailIn, EmailPrefsIn
from ..security import csrf_protected

T = TypeVar("T")
router = APIRouter()


def _call(fn: Callable[[], T]) -> T:
    try:
        return fn()
    except KeyError:
        raise HTTPException(401, "会话已失效") from None


@router.post("/api/email/start")
def email_start(body: EmailIn, request: Request, sess: Any = Depends(csrf_protected)) -> dict[str, Any]:
    return _call(lambda: notify.start_verification(sess["id"], body.email, http.client_ip(request)))


@router.post("/api/email/verify")
def email_verify(body: EmailCodeIn, sess: Any = Depends(csrf_protected)) -> dict[str, Any]:
    return _call(lambda: notify.confirm(sess["id"], body.code))


@router.post("/api/email/remove")
def email_remove(sess: Any = Depends(csrf_protected)) -> dict[str, Any]:
    return _call(lambda: notify.remove(sess["id"]))


@router.post("/api/email/prefs")
def email_prefs(body: EmailPrefsIn, sess: Any = Depends(csrf_protected)) -> dict[str, Any]:
    return _call(lambda: notify.set_prefs(sess["id"], body.notify_status, body.notify_changes))


@router.post("/api/email/test")
def email_test(request: Request, sess: Any = Depends(csrf_protected)) -> dict[str, Any]:
    return _call(lambda: notify.send_test(sess["id"], http.client_ip(request)))
