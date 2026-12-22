"""并行抢一门。提交和查询分别占用窗口，慢查询不会挡住后续志愿。"""
from __future__ import annotations

import time
from collections import deque
from collections.abc import Callable
from concurrent.futures import FIRST_COMPLETED, Future, ThreadPoolExecutor, wait
from contextlib import ExitStack
from dataclasses import dataclass
from typing import Any

from ..polite import OPENING_MIN_INTERVAL, SELECTION_MIN_INTERVAL, PoliteSession, selection_opening
from .models import RESULT_POLL_SECONDS

WINDOW = 3
OPENING_WINDOW = 6


@dataclass
class Choice:
    lesson: dict[str, Any]
    request_id: str | None = None
    resumed: bool = False
    next_poll: float = 0
    error: str = ""
    missing_ack: bool = False


class _Queue:
    def __init__(self, choices: list[Choice]) -> None:
        self.fresh = deque(choice for choice in choices if choice.request_id is None)
        self.polls = deque(choice for choice in choices if choice.request_id is not None)
        self.deferred: deque[Choice] = deque()
        self.polling = 0
        self.next_submit = 0.0

    def take(self, can_submit: bool, window: int) -> tuple[Choice | None, float | None]:
        if not can_submit:
            self.fresh.clear()
            self.deferred.clear()
        # 仍有新志愿时，留一个位置给提交。先给每个志愿一次机会，再查第二次。
        if self.polls and (not self.fresh or self.polling < window - 1):
            self.polling += 1
            return self.polls.popleft(), None
        if self.fresh:
            if (delay := self.next_submit - time.monotonic()) > 0:
                return None, delay
            self.next_submit = time.monotonic() + (OPENING_MIN_INTERVAL if window == OPENING_WINDOW else SELECTION_MIN_INTERVAL)
            return self.fresh.popleft(), None
        if self.deferred:
            self.polling += 1
            return self.deferred.popleft(), None
        return None, None

    def complete(self, choice: Choice, was_poll: bool, needs_poll: bool) -> None:
        if was_poll:
            self.polling -= 1
        if needs_poll:
            if was_poll:
                choice.next_poll = time.monotonic() + RESULT_POLL_SECONDS
                self.deferred.append(choice)
            else:
                self.polls.append(choice)


def run_window(
    session: PoliteSession,
    choices: list[Choice],
    can_submit: Callable[[], bool],
    attempt: Callable[[PoliteSession, Choice], bool],
    start_at: float,
) -> None:
    """开抢最多六个在途操作，平时三个。请求号写入数据库后才允许查询。"""
    queue = _Queue(choices)
    active: dict[Future[bool], tuple[PoliteSession, Choice, bool]] = {}
    with ExitStack() as resources:
        size = min(OPENING_WINDOW if selection_opening(start_at) else WINDOW, len(choices))
        if isinstance(session, PoliteSession):
            session.enable_selection_burst(can_submit)
            resources.callback(session.enable_selection_burst)
            available = [resources.enter_context(session.selection_worker(can_submit)) for _ in range(size - 1)]
            available.append(session)
        else:
            available = [session] * size
        pool = resources.enter_context(ThreadPoolExecutor(max_workers=OPENING_WINDOW, thread_name_prefix="selection-race"))
        while True:
            delay = None
            window = OPENING_WINDOW if selection_opening(start_at) else WINDOW
            if available and len(active) < window:
                choice, delay = queue.take(can_submit(), window)
                if choice is not None:
                    worker = available.pop()
                    was_poll = choice.request_id is not None
                    active[pool.submit(attempt, worker, choice)] = (worker, choice, was_poll)
                    continue
            if not active:
                if delay is None:
                    return
                time.sleep(delay)
                continue
            done, _ = wait(active, timeout=delay, return_when=FIRST_COMPLETED)
            for future in done:
                worker, finished, was_poll = active.pop(future)
                available.append(worker)
                queue.complete(finished, was_poll, future.result())
