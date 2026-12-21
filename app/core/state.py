"""Typed helpers for preserving in-memory runtime state across hot reloads."""
from __future__ import annotations

from collections.abc import Callable
from typing import Any, TypeVar, cast

T = TypeVar("T")


def preserve(namespace: dict[str, Any], name: str, factory: Callable[[], T]) -> T:
    """Return an existing value from module globals if present, otherwise initialize via factory()."""
    if name in namespace:
        existing = namespace[name]
        if existing is not None:
            return cast(T, existing)
    return factory()


def preserve_value(namespace: dict[str, Any], name: str, default: T) -> T:
    """Return an existing value from module globals (including falsy values like 0 or None) if present."""
    if name in namespace:
        return cast(T, namespace[name])
    return default
