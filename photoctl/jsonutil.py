"""JSON emit, parse, and MCP list wrapping."""

from __future__ import annotations

import json
import sys
from typing import Any

RESULT_BYTE_LIMIT = 48_000
STDERR_BYTE_LIMIT = 16_000


def dumps(value: Any, *, pretty: bool = True) -> str:
    if pretty:
        return json.dumps(value, indent=2, ensure_ascii=False, sort_keys=True)
    return json.dumps(value, ensure_ascii=False, separators=(",", ":"), sort_keys=True)


def parse_json(text: str) -> Any | None:
    trimmed = text.strip()
    if not trimmed:
        return None
    try:
        return json.loads(trimmed)
    except json.JSONDecodeError:
        return None


def wrap_list(value: Any) -> Any:
    """Wrap a bare JSON array as {items, count} for MCP structuredContent."""

    if isinstance(value, list):
        return {"items": value, "count": len(value)}
    return value


def emit_json(value: Any, *, pretty: bool = True, stream: Any = None) -> None:
    handle = sys.stdout if stream is None else stream
    handle.write(dumps(value, pretty=pretty) + "\n")


def emit_error(*, code: str, message: str, status: str = "error") -> None:
    emit_json({"status": status, "code": code, "message": message}, stream=sys.stderr)


def clip(text: str, limit: int) -> tuple[str, bool]:
    data = text.encode("utf-8")
    if len(data) <= limit:
        return text, False
    return data[:limit].decode("utf-8", "ignore"), True
