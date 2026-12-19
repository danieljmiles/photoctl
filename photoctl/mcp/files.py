"""Files sent by an AI app, and files it can download.

This is MCP's draft Files extension (`io.modelcontextprotocol/files`), for
protocol 2026-07-28. The draft still changes: this follows
modelcontextprotocol/experimental-ext-file-uploads at de5d3fb (2026-12-18).
Every object the draft defines is built in this file or in uploads.py.

A file argument is a `FileInput`: `id`, `name`, `mimeType`, `size`, and either
`data` (base64, in the request) or nothing, in which case the app sends the
bytes to an address the server names (uploads.py, HTTP only).
"""

from __future__ import annotations

import base64
import binascii
import hashlib
import re
from dataclasses import dataclass
from typing import Any

FILES_EXTENSION = "io.modelcontextprotocol/files"
#: The largest file `photoctl_match` takes.
MAX_FILE_BYTES = 4 * 1024**3
#: RFC 9110 type/subtype, optionally with parameters; no control characters.
_MEDIA_TYPE = re.compile(r"[A-Za-z0-9!#$&^_.+-]{1,127}/[A-Za-z0-9!#$&^_.+-]{1,127}([ \t]*;[\x20-\x7e]*)?")

FILE_INPUT_SCHEMA: dict[str, Any] = {
    "type": "object",
    "x-mcp-file": {"maxSize": MAX_FILE_BYTES},
    "properties": {
        "id": {"type": "string", "minLength": 1, "maxLength": 128},
        "name": {"type": "string"},
        "mimeType": {"type": "string"},
        "size": {"type": "integer", "minimum": 0},
        "digest": {
            "type": "object",
            "properties": {"algorithm": {"const": "sha-256"}, "value": {"type": "string"}},
            "required": ["algorithm", "value"],
        },
        "data": {"type": "string"},
    },
    "required": ["id", "mimeType", "size"],
}


class FileInputError(ValueError):
    """A file the tool cannot use. Reported as a tool error, not a protocol error."""


@dataclass(frozen=True)
class FileInput:
    id: str
    name: str
    size: int
    data: str | None
    digest: str | None


def parse_file_input(value: dict[str, Any]) -> FileInput:
    """Check everything about a FileInput that needs no bytes."""

    file_id, name, size, digest = value.get("id"), value.get("name"), value.get("size"), value.get("digest")
    if not isinstance(file_id, str) or not 1 <= len(file_id) <= 128:
        raise FileInputError("file.id must be 1 to 128 characters.")
    if not isinstance(value.get("mimeType"), str) or not _MEDIA_TYPE.fullmatch(value["mimeType"]):
        raise FileInputError("file.mimeType must be a media type such as image/heic.")
    if isinstance(size, bool) or not isinstance(size, int) or size < 0:
        raise FileInputError("file.size must be a whole number of bytes.")
    if name is not None and not isinstance(name, str):
        raise FileInputError("file.name must be a string.")
    if "data" in value and not isinstance(value["data"], str):
        raise FileInputError("file.data must be base64 text.")
    if digest is not None and not (
        isinstance(digest, dict) and digest.get("algorithm") == "sha-256" and isinstance(digest.get("value"), str)
    ):
        raise FileInputError("file.digest must be {algorithm: sha-256, value}.")
    if size == 0:
        raise FileInputError("The file is empty.")
    if size > MAX_FILE_BYTES:
        raise FileInputError(f"The file is {size} bytes; the limit is {MAX_FILE_BYTES}.")
    return FileInput(file_id, _base_name(name), size, value.get("data"), digest["value"] if digest else None)


def _base_name(name: str | None) -> str:
    """The app's file name, for search and messages only. It never becomes a path."""

    base = re.sub(r"[\x00-\x1f\x7f-\x9f]", "", (name or "").replace("\\", "/").rsplit("/", 1)[-1]).strip()
    return base[:255] or "file"


def decode_inline(file: FileInput) -> bytes:
    try:
        raw = base64.b64decode(file.data or "", validate=True)
    except (binascii.Error, ValueError):
        raise FileInputError("file.data is not valid base64.") from None
    if len(raw) != file.size:
        raise FileInputError(f"file.size says {file.size} bytes but file.data holds {len(raw)}.")
    check_digest(file, hashlib.sha256(raw).digest())
    return raw


def check_digest(file: FileInput, actual: bytes) -> None:
    if file.digest is not None and file.digest.rstrip("=") != base64url(actual):
        raise FileInputError("The file does not match its SHA-256 digest.")


def base64url(raw: bytes) -> str:
    return base64.urlsafe_b64encode(raw).decode("ascii").rstrip("=")


_MIME_TYPES = {
    "heic": "image/heic", "heif": "image/heif", "jpg": "image/jpeg", "jpeg": "image/jpeg", "png": "image/png",
    "gif": "image/gif", "tif": "image/tiff", "tiff": "image/tiff", "webp": "image/webp", "dng": "image/x-adobe-dng",
    "mov": "video/quicktime", "mp4": "video/mp4", "m4v": "video/x-m4v",
}


def mime_type_for(filename: str) -> str:
    return _MIME_TYPES.get(filename.rpartition(".")[2].lower(), "application/octet-stream")
