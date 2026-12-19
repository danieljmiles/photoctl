"""A synthetic Capability Host, so tests never touch the real one.

`FakeCapabilityHost` binds a real Unix socket with the same ownership and
permission bits the installer produces, and speaks the same framing the
signed host speaks: a 4-byte big-endian length followed by one JSON object.
Tests drive it with a handler, so protocol behaviour is exercised for real
rather than by patching the socket module away.

The socket lives under a short /tmp directory on purpose. A Unix socket
path is capped near 104 bytes, and pytest's tmp_path is long enough to
cross that on macOS.
"""

from __future__ import annotations

import base64
import contextlib
import json
import os
import shutil
import socket
import struct
import tempfile
import threading
from collections.abc import Callable
from pathlib import Path
from typing import Any

from photoctl import PROTOCOL_VERSION

Handler = Callable[[dict[str, Any]], Any]


#: Return this from a handler to close the connection without answering.
HANG_UP = object()


def ok_run(
    stdout: str = "[]",
    *,
    exit_code: int = 0,
    stderr: str = "",
    preview: bytes = b"",
    preview_error: dict[str, str] | None = None,
) -> dict[str, Any]:
    """Build the response shape the host returns for `operation: run`."""
    payload: dict[str, Any] = {
        "status": "ok",
        "protocolVersion": PROTOCOL_VERSION,
        "exitCode": exit_code,
        "stdoutBase64": base64.b64encode(stdout.encode("utf-8")).decode("ascii"),
        "stderrBase64": base64.b64encode(stderr.encode("utf-8")).decode("ascii"),
    }
    if preview:
        payload["previewBase64"] = base64.b64encode(preview).decode("ascii")
    if preview_error is not None:
        payload["previewError"] = preview_error
    return payload


def default_handler(request: dict[str, Any]) -> Any:
    """Answer every operation the broker knows, with empty but valid data."""
    operation = request.get("operation")
    if operation == "ping":
        return {"status": "ok", "protocolVersion": PROTOCOL_VERSION}
    if operation == "status":
        return {
            "status": "ok",
            "protocolVersion": PROTOCOL_VERSION,
            "ready": True,
            "fullReady": True,
            "scope": "photos-read",
            "permissions": {"photos": "authorized"},
            "library": {"opened": True, "authorization": "authorized", "limited": False},
        }
    if operation in {"permissionStatus", "requestPermission"}:
        return {
            "status": "ok",
            "protocolVersion": PROTOCOL_VERSION,
            "permissions": {"photos": "authorized"},
        }
    if operation == "run":
        return ok_run("[]")
    return {"status": "error", "code": "unknown_operation", "message": str(operation)}


class FakeCapabilityHost:
    """A listening Unix socket that answers like the signed host."""

    def __init__(
        self,
        handler: Handler | None = None,
        *,
        socket_mode: int = 0o600,
        parent_mode: int = 0o700,
    ) -> None:
        self.handler: Handler = handler or default_handler
        self.requests: list[dict[str, Any]] = []
        self._socket_mode = socket_mode
        self._parent_mode = parent_mode
        self._root = Path(tempfile.mkdtemp(prefix="pc", dir="/tmp"))
        self.path = self._root / "capability-host.sock"
        self._server: socket.socket | None = None
        self._thread: threading.Thread | None = None
        self._stop = threading.Event()

    def __enter__(self) -> FakeCapabilityHost:
        os.chmod(self._root, self._parent_mode)
        server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        server.bind(str(self.path))
        os.chmod(self.path, self._socket_mode)
        server.listen(8)
        server.settimeout(0.2)
        self._server = server
        self._thread = threading.Thread(target=self._serve, daemon=True)
        self._thread.start()
        return self

    def __exit__(self, *_exc: object) -> None:
        self.close()

    def close(self) -> None:
        self._stop.set()
        # Wake accept() now; waiting out its timeout cost every test 0.2 s.
        with contextlib.suppress(OSError), socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as waker:
            waker.connect(str(self.path))
        if self._thread is not None:
            self._thread.join(timeout=3)
        if self._server is not None:
            self._server.close()
        shutil.rmtree(self._root, ignore_errors=True)

    def install(self, monkeypatch) -> FakeCapabilityHost:
        """Point the broker at this socket for the rest of the test."""
        monkeypatch.setenv("PHOTOCTL_CAPABILITY_HOST_SOCKET", str(self.path))
        return self

    # --- server loop ------------------------------------------------------

    def _serve(self) -> None:
        assert self._server is not None
        while not self._stop.is_set():
            try:
                connection, _ = self._server.accept()
            except (TimeoutError, OSError):
                continue
            try:
                self._answer(connection)
            except (OSError, EOFError, ValueError):
                pass
            finally:
                connection.close()

    def _answer(self, connection: socket.socket) -> None:
        connection.settimeout(5)
        # recvmsg, like the signed host, so an open file sent with the
        # request (export) arrives with its first bytes.
        first, descriptors, _flags, _address = socket.recv_fds(connection, 4, 4)
        if not first:
            raise EOFError("fake host peer closed")
        header = first + _read_exactly(connection, 4 - len(first))
        (length,) = struct.unpack("!I", header)
        body = _read_exactly(connection, length)
        request = json.loads(body)
        self.requests.append(request)
        if descriptors:
            request["_descriptors"] = descriptors
        try:
            reply = self.handler(request)
        finally:
            for descriptor in descriptors:
                os.close(descriptor)
        if reply is HANG_UP or reply is None:
            return
        if isinstance(reply, (bytes, bytearray)):
            connection.sendall(bytes(reply))
            return
        encoded = json.dumps(reply).encode("utf-8")
        connection.sendall(struct.pack("!I", len(encoded)) + encoded)


def _read_exactly(connection: socket.socket, size: int) -> bytes:
    chunks = bytearray()
    while len(chunks) < size:
        chunk = connection.recv(size - len(chunks))
        if not chunk:
            raise EOFError("fake host peer closed")
        chunks.extend(chunk)
    return bytes(chunks)
