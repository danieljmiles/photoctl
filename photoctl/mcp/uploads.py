"""File transfer beside the HTTP endpoint (the draft Files extension).

Uploads:

1. The app calls a tool with a FileInput that has no `data`.
2. The server answers `input_required`, with an upload address and a signed
   `requestState` that ties the address to this exact call.
3. The app PUTs the bytes there, under the MCP address, with its MCP token.
4. The app repeats the call with the `requestState`. The server checks the
   state, the arguments, and the bytes, then runs the tool.

Downloads: an export's result lists an address for each new file, and the app
GETs it with its token.

The endpoint has one token and so one caller, which is why nothing here
records who asked. stdio has no web address, so the draft allows neither
there; a stdio client sends the bytes in the request, or a path.
"""

from __future__ import annotations

import base64
import hashlib
import hmac
import json
import os
import secrets
import shutil
import stat
import threading
import time
from dataclasses import dataclass
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, BinaryIO

from ..paths import ensure_private_dir, support_dir
from .files import FILES_EXTENSION, FileInput, FileInputError, base64url, check_digest, mime_type_for
from .jsonrpc import INVALID_PARAMS, JsonRpcError

UPLOAD_WINDOW = 30 * 60
#: Longer than the upload window, so an upload started at the last moment can
#: still be used.
STATE_WINDOW = 60 * 60
DOWNLOAD_WINDOW = 60 * 60
#: Longer than any upload can wait and any call that reads it can run.
STALE_AFTER = 4 * 60 * 60
#: Free space an upload must leave.
MIN_FREE_BYTES = 1024**3
CHUNK = 1 << 20


def uploads_dir() -> Path:
    return support_dir() / "uploads"


def _timestamp(seconds: float) -> str:
    return datetime.fromtimestamp(seconds, tz=timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def _canonical(value: Any) -> Any:
    """Equal JSON values encode the same way: `1.0` becomes `1`. Member order
    is handled by `sort_keys`."""

    if isinstance(value, dict):
        return {key: _canonical(item) for key, item in value.items()}
    if isinstance(value, list):
        return [_canonical(item) for item in value]
    return int(value) if isinstance(value, float) and value.is_integer() else value


def _call_digest(tool: str, arguments: dict[str, Any]) -> str:
    encoded = json.dumps([tool, _canonical(arguments)], sort_keys=True, separators=(",", ":"))
    return hashlib.sha256(encoded.encode("utf-8")).hexdigest()


@dataclass
class Upload:
    path: Path
    size: int
    closes: float  # no new PUT after this
    expires: float  # the bytes are deleted after this
    claimed: bool = False
    digest: bytes | None = None  # set once every byte is stored


@dataclass(frozen=True)
class Download:
    path: Path
    size: int
    mime_type: str
    identity: tuple[int, int, int]
    expires: float


class FileTransfers:
    def __init__(self, root: Path | None = None):
        self.root = ensure_private_dir(root or uploads_dir())
        self._key = secrets.token_bytes(32)
        self._lock = threading.Lock()
        self._uploads: dict[str, Upload] = {}
        self._downloads: dict[str, Download] = {}
        self._used: dict[str, float] = {}
        self.sweep()

    def sweep(self) -> None:
        """Delete uploads nobody came back for, and files left by a server that
        stopped. Every server on this Mac shares the folder, so a file young
        enough to be in use stays."""

        with self._lock:
            self._expire()
        for stale in self.root.iterdir():
            try:
                info = stale.lstat()
            except OSError:
                continue
            if stat.S_ISREG(info.st_mode) and info.st_mtime < time.time() - STALE_AFTER:
                stale.unlink(missing_ok=True)

    # ── Uploads ─────────────────────────────────────────────────────────────

    def request_upload(self, tool: str, arguments: dict[str, Any], file: FileInput) -> dict[str, Any]:
        now = int(time.time())
        upload_id = secrets.token_urlsafe(24)
        with self._lock:
            self._expire()
            waiting = sum(upload.size for upload in self._uploads.values() if upload.digest is None)
            if shutil.disk_usage(self.root).free < waiting + file.size + MIN_FREE_BYTES:
                raise FileInputError("There is not enough free disk space on the Mac for this upload.")
            self._uploads[upload_id] = Upload(
                self.root / upload_id, file.size, closes=now + UPLOAD_WINDOW, expires=now + STATE_WINDOW
            )
        state = {
            "call": _call_digest(tool, arguments), "upload": upload_id,
            "expires": now + STATE_WINDOW, "nonce": secrets.token_urlsafe(16),
        }
        target = {
            "fileId": file.id,
            "path": f"/uploads/{upload_id}",
            "method": "PUT",
            "headers": {"Content-Type": "application/octet-stream"},
            "credentials": "include",
            "expiresAt": _timestamp(now + UPLOAD_WINDOW),
        }
        return {
            "resultType": "input_required",
            "requestState": self._sign(state),
            "_meta": {FILES_EXTENSION: {"uploads": [target]}},
        }

    def take_upload(self, request_state: Any, tool: str, arguments: dict[str, Any], file: FileInput) -> Path:
        """The uploaded bytes for a repeated call. The caller owns the file.

        The order is the draft's: the state, then the call, then the bytes, and
        only then is the state used up, so a retry that comes too early can be
        sent again.
        """

        state = self._verify(request_state)
        if state["call"] != _call_digest(tool, arguments):
            raise JsonRpcError(INVALID_PARAMS, "requestState belongs to a different tool call")
        with self._lock:
            self._expire()
            if state["nonce"] in self._used:
                raise JsonRpcError(INVALID_PARAMS, "requestState was already used")
            upload = self._uploads.get(state["upload"])
            if upload is None or upload.digest is None:
                raise FileInputError("The file has not finished uploading. Repeat the call after the upload succeeds.")
            check_digest(file, upload.digest)
            self._used[state["nonce"]] = state["expires"]
            del self._uploads[state["upload"]]
        return upload.path

    def receive(self, upload_id: str, length: int, stream: BinaryIO) -> tuple[int, str]:
        """Store one PUT body. Returns an HTTP status and a short message."""

        with self._lock:
            self._expire()
            upload = self._uploads.get(upload_id)
            if upload is None or upload.closes < time.time():
                return 404, "No upload is waiting at this address."
            if upload.claimed:
                return 409, "This address takes one upload."
            if length != upload.size:
                return 400, f"This upload must be exactly {upload.size} bytes."
            upload.claimed = True
        digest = hashlib.sha256()
        try:
            descriptor = os.open(upload.path, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
            with os.fdopen(descriptor, "wb") as handle:
                remaining = length
                while remaining:
                    chunk = stream.read(min(CHUNK, remaining))
                    if not chunk:
                        raise OSError("the upload ended early")
                    handle.write(chunk)
                    digest.update(chunk)
                    remaining -= len(chunk)
        except OSError:
            # The same address can be tried again until it closes.
            upload.path.unlink(missing_ok=True)
            upload.claimed = False
            return 400, "The upload did not finish."
        with self._lock:
            upload.digest = digest.digest()
        return 201, "Stored."

    def keep_inline(self, raw: bytes) -> Path:
        """Write bytes that came in the request to a private file."""

        path = self.root / secrets.token_urlsafe(24)
        with os.fdopen(os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600), "wb") as handle:
            handle.write(raw)
        return path

    # ── Downloads ───────────────────────────────────────────────────────────

    def offer_download(self, path: Path, sha256_hex: str) -> dict[str, Any] | None:
        """An address for a file PhotoCTL just exported, or None if it is gone."""

        try:
            info = path.lstat()
        except OSError:
            return None
        token = secrets.token_urlsafe(24)
        expires = time.time() + DOWNLOAD_WINDOW
        entry = Download(path, info.st_size, mime_type_for(path.name), _identity(info), expires)
        with self._lock:
            self._expire()
            self._downloads[token] = entry
        return {
            "name": path.name,
            "mimeType": entry.mime_type,
            "size": entry.size,
            "digest": {"algorithm": "sha-256", "value": base64url(bytes.fromhex(sha256_hex))},
            "path": f"/downloads/{token}",
            "credentials": "include",
            "expiresAt": _timestamp(expires),
        }

    def open_download(self, token: str) -> tuple[Download, BinaryIO] | None:
        """The offered file, only while it is still the one PhotoCTL exported."""

        with self._lock:
            self._expire()
            entry = self._downloads.get(token)
        if entry is None:
            return None
        try:
            handle = os.fdopen(os.open(entry.path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK), "rb")
        except OSError:
            return None
        if _identity(os.fstat(handle.fileno())) != entry.identity:
            handle.close()
            return None
        return entry, handle

    # ── Internals ───────────────────────────────────────────────────────────

    def _sign(self, state: dict[str, Any]) -> str:
        body = base64url(json.dumps(state, sort_keys=True).encode("utf-8"))
        return f"{body}.{self._mac(body)}"

    def _mac(self, body: str) -> str:
        return base64url(hmac.new(self._key, body.encode("utf-8"), hashlib.sha256).digest())

    def _verify(self, value: Any) -> dict[str, Any]:
        body, _, mac = value.partition(".") if isinstance(value, str) else ("", "", "")
        if not hmac.compare_digest(mac.encode("utf-8"), self._mac(body).encode("utf-8")):
            raise JsonRpcError(INVALID_PARAMS, "requestState was not issued by this server, or the server restarted")
        state = json.loads(base64.urlsafe_b64decode(body + "=" * (-len(body) % 4)))
        if state["expires"] < time.time():
            raise JsonRpcError(INVALID_PARAMS, "requestState expired. Call the tool again without it.")
        return state

    def _expire(self) -> None:
        now = time.time()
        for key in [key for key, upload in self._uploads.items() if upload.expires < now]:
            self._uploads.pop(key).path.unlink(missing_ok=True)
        for key in [key for key, entry in self._downloads.items() if entry.expires < now]:
            del self._downloads[key]
        for key in [key for key, expires in self._used.items() if expires < now]:
            del self._used[key]


def _identity(info: os.stat_result) -> tuple[int, int, int]:
    return info.st_dev, info.st_ino, info.st_mtime_ns
