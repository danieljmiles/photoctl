"""What an agent is sent of a result.

Every field an agent reads costs it context, and most of a Photos row is
the same for every row: three identifiers for one photo, flags that are
false, sizes nobody asked about. A list keeps what tells its rows apart, and
`photoctl_lookup` the whole record. `photoctl_run` answers exactly what the
command printed.
"""

from __future__ import annotations

import json
from typing import Any

from ..jsonutil import parse_json
from .catalog import RAW_NOTE, raw_applies

#: The numeric id stands for these.
_IDENTIFIERS = {"localIdentifier", "cloudIdentifier"}
#: Only in the whole record.
_ASSET_DETAIL = {"uti", "pixelWidth", "pixelHeight", "inCloud", "addedDate", "modificationDate"}
#: What nearly every row says, so an agent is told only when it differs.
_USUAL = {"mediaType": "photo", "locallyAvailable": True, "sourceType": "userLibrary", "playbackStyle": "image", "type": "user"}
#: Healthy or not, these describe the installation. `photoctl_run` has them.
_DOCTOR_DETAIL = {"capabilityHost", "mcp", "commandScope", "library", "agent_note"}
_WHOLE_RECORDS = {"photoctl_lookup", "photoctl_info", "photoctl_show"}


def result_text(payload: dict[str, Any], arguments: dict[str, Any] | None = None) -> str:
    """The one text block a tool answers with."""

    value = payload["result"]
    problem = parse_json(payload["stderr"]) if payload["stderr"] else None
    if payload["succeeded"]:
        if not value and payload["stdout"]:
            return payload["stdout"]
        if payload["tool"] != "photoctl_run":
            value = _lean(value, payload["tool"], arguments or {})
            if payload["tool"] == "photoctl_search" and isinstance(value, dict) and raw_applies(arguments or {}):
                value = {"filter": RAW_NOTE, **value}
        if payload["stderr"]:
            value = {**value, "notice": problem or payload["stderr"]}
    else:
        value = {**value, **problem} if isinstance(problem, dict) else {**value, "message": payload["stderr"] or payload["stdout"]}
        value.pop("status", None)
    return json.dumps(value, ensure_ascii=False, separators=(",", ":"))


def _lean(value: Any, tool: str, arguments: dict[str, Any]) -> Any:
    if not isinstance(value, dict):
        return value
    if tool == "photoctl_doctor":
        value = {key: item for key, item in value.items() if key not in _DOCTOR_DETAIL}
        value["checks"] = [check for check in value.get("checks") or [] if check.get("status") != "ok"]
        return value
    detail: set[str] = set()
    if tool not in _WHOLE_RECORDS:
        # The date a list is sorted or filtered by is worth its place.
        sort = arguments.get("sort")
        shown = {"modificationDate"} if sort == "modified" else set()
        if sort == "added" or arguments.get("added_since") or arguments.get("added_until"):
            shown = {"addedDate"}
        if tool == "photoctl_duplicates":  # says which copy came first
            shown = {"addedDate"}
        detail = _ASSET_DETAIL - shown
    value = _rows(value, detail)
    coverage = value.get("coverage")
    # Read to the end, or to the limit: nextCursor tells those apart.
    if isinstance(coverage, dict) and coverage.get("stoppedBy") in {"end", "limit"} and not coverage.get("unreadable"):
        if coverage.get("complete") or value.get("nextCursor"):
            del value["coverage"]
    return value


def _rows(value: Any, detail: set[str]) -> Any:
    if isinstance(value, list):
        return [_rows(item, detail) for item in value]
    if not isinstance(value, dict):
        return value
    if "assetCount" in value:
        row = _row(value, {"subtype"})
        row.update({key: row[key][:10] for key in ("startDate", "endDate") if isinstance(row.get(key), str)})
        return row
    if "localIdentifier" in value:
        return _row(value, detail)
    return {key: _rows(item, detail) for key, item in value.items()}


def _row(row: dict[str, Any], detail: set[str]) -> dict[str, Any]:
    if row.get("id") is not None:
        detail = detail | _IDENTIFIERS
    return {
        key: _rows(item, detail)
        for key, item in row.items()
        if key not in detail and _USUAL.get(key) != item and (key == "locallyAvailable" or item not in (None, False, "", [], {}))
    }
