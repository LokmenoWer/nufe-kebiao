"""Unified application error hierarchy for HTTP boundary mapping."""
from __future__ import annotations


class AppError(Exception):
    """Base domain error translated uniformly into HTTP responses by FastAPI."""

    default_status: int = 500

    def __init__(
        self,
        message: str = "",
        status: int | None = None,
        *,
        headers: dict[str, str] | None = None,
        retry_after: int | None = None,
    ) -> None:
        super().__init__(message)
        self.status: int = self.default_status if status is None else status
        self.retry_after: int | None = retry_after
        merged: dict[str, str] = dict(headers) if headers else {}
        if retry_after is not None and "Retry-After" not in merged:
            merged["Retry-After"] = str(retry_after)
        self.headers: dict[str, str] | None = merged or None
