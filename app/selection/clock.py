"""仅从本次选课预热的教务响应估计开放时刻，不修改系统时间。"""
from __future__ import annotations

from collections.abc import Iterator
from contextlib import contextmanager
from contextvars import ContextVar
from dataclasses import dataclass
from email.utils import format_datetime, parsedate_to_datetime
from math import inf

import requests

from .. import db
from .models import API_BASE, ENTRY_URL, PREPARE_SECONDS

MAX_OFFSET = 10.0
MAX_RTT = 1.0


@dataclass
class OpeningClock:
    start_at: float
    end_at: float
    lower: float = -inf
    upper: float = inf

    def observe(self, response: requests.Response, sent: float, received: float) -> None:
        if not 0 <= received - sent <= MAX_RTT or response.status_code != 200 or response.history:
            return
        if response.url != ENTRY_URL and not (response.url or "").startswith(API_BASE + "/selected-lessons/"):
            return
        headers = response.headers
        if headers.get("Age", "0") != "0" or "hit" in headers.get("X-Cache", "").lower():
            return
        value = headers.get("Date", "")
        if len(value) != 29 or not value.endswith(" GMT"):
            return
        try:
            # 只接受完整的 HTTP GMT 时间，排除缺少时区、重复头等情况。
            stamp = parsedate_to_datetime(value)
            if format_datetime(stamp, usegmt=True) != value:
                return
            second = stamp.timestamp()
        except (ValueError, OverflowError, OSError):
            return
        # Date 向下取整到秒，生成响应的时刻落在本机发送到接收之间。
        self.lower = max(self.lower, second - received)
        self.upper = min(self.upper, second + 1 - sent)

    @property
    def trigger_at(self) -> float:
        # 区间包含 0 时无需调时。确定偏差时取教务时钟的下界，避免提前提交。
        if self.lower >= self.upper or self.lower <= 0 <= self.upper or abs(self.lower) > MAX_OFFSET:
            return self.start_at
        target = self.start_at - self.lower
        return target if target < self.end_at else self.start_at


# 令牌过期可能更换会话，采样范围随当前执行任务走，不跨用户、线程或重试。
_active: ContextVar[OpeningClock | None] = ContextVar("selection_clock", default=None)


@contextmanager
def warmup(start_at: float, end_at: float, *, calibrate: bool) -> Iterator[OpeningClock]:
    clock = OpeningClock(start_at, end_at)
    enabled = calibrate and -MAX_OFFSET < start_at - db.now() <= PREPARE_SECONDS
    token = _active.set(clock if enabled else None)
    try:
        yield clock
    finally:
        token.var.reset(token)


def observe(response: requests.Response, sent: float) -> None:
    if (clock := _active.get()) is not None:
        clock.observe(response, sent, db.now())
