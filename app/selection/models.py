"""Constants and exceptions for NUFE course selection."""
from __future__ import annotations

from zoneinfo import ZoneInfo

from ..core.errors import AppError

ENTRY_URL = "https://jwxt.nufe.edu.cn/student/for-std/course-select"
API_BASE = "https://jwxt.nufe.edu.cn/course-selection-api/api/v1/student/course-select"
PREPARE_SECONDS = 20
ASSISTANT_ONLINE_SECONDS = 45
MAX_LESSONS = 500
STD_COUNT_BATCH = 200
FINAL_RETRIES = 3
RESULT_POLLS = 8
RESULT_POLL_SECONDS = 0.25
RETRY_SECONDS = 0.2
MAX_EVENTS = 100
WORKERS = 4
TZ = ZoneInfo("Asia/Shanghai")


class SelectionError(AppError):
    default_status = 400

    def __init__(self, message: str, status: int = 400, retryable: bool = False) -> None:
        super().__init__(message, status=status)
        self.retryable = retryable


class SelectionFailed(Exception):
    def __init__(self, message: str, retryable: bool = False) -> None:
        super().__init__(message)
        self.retryable = retryable


class SelectionUncertain(Exception):
    """Request may have been accepted by the school; keep request_id and reconcile instead of moving on."""
