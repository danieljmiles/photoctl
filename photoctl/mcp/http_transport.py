"""Streamable HTTP transport plus loopback endpoint config and LaunchAgent."""

from __future__ import annotations

import base64
import fcntl
from contextlib import contextmanager, suppress
import http.server
import json
import os
import plistlib
import re
import secrets
import stat
import tempfile
import subprocess
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
import uuid
from datetime import datetime
from pathlib import Path
from typing import Any

from .. import launch_agents
from ..paths import config_dir, ensure_private_dir
from . import HTTP_AGENT_LABEL, HTTP_DEFAULT_PORT, SERVER_NAME
from . import credentials
from .jsonrpc import (
    HEADER_MISMATCH,
    INVALID_PARAMS,
    INVALID_REQUEST,
    METHOD_NOT_FOUND,
    MISSING_CLIENT_CAPABILITY,
    PARSE_ERROR,
    UNSUPPORTED_PROTOCOL_VERSION,
    error_response,
    is_notification,
)
from .protocol import (
    CLIENT_CAPABILITIES_META,
    HTTP,
    LATEST_LEGACY_VERSION,
    LEGACY_VERSIONS,
    MODERN_VERSION,
    PROTOCOL_VERSION_META,
    SERVER_INFO,
)
from .server import Dispatcher, batch_error, debug
from .uploads import FileTransfers

HTTP_MAX_BODY = 8 * 1024 * 1024
#: Where files go in and out. Tailscale Serve strips the /photoctl mount.
TRANSFER_PATH = re.compile(r"/(uploads|downloads)/([A-Za-z0-9_-]{16,64})")
#: The argument the Mcp-Name header repeats, for each method that needs it.
NAME_FIELDS = {
    "tools/call": "name",
    "prompts/get": "name",
    "resources/read": "uri",
    "tasks/get": "taskId",
    "tasks/update": "taskId",
    "tasks/cancel": "taskId",
}
HTTP_HEALTH_PATH = "/health"
LOOPBACK_HOSTS = frozenset({"127.0.0.1", "localhost", "::1"})
SUPPORTED_VERSIONS = (MODERN_VERSION, *LEGACY_VERSIONS)
HTTP_CONFIG_FILENAME = "mcp-http.json"
#: Tailscale sets this on requests that came in through Funnel, from the
#: public internet, and deletes any copy a client sends.
FUNNEL_HEADER = "Tailscale-Funnel-Request"
#: Connections served at once. Each holds a thread; past this, new ones are closed.
MAX_CONNECTIONS = 32
SWEEP_SECONDS = 10 * 60


def host_of(value: str | None) -> str:
    """The host name in an Origin URL or a Host header, lowercased.

    `urlsplit` drops userinfo, so `http://localhost@example.com` is
    example.com, not loopback. A value it cannot parse, such as
    `http://[::1]@example.com`, comes back whole, which no allowed-host
    list contains.
    """

    if not value:
        return ""
    candidate = value.strip()
    try:
        parsed = urllib.parse.urlsplit(candidate if "://" in candidate else f"//{candidate}")
        return (parsed.hostname or "").lower()
    except ValueError:
        return candidate.lower()


def _decode_header_value(value: str) -> str:
    if value.startswith("=?base64?") and value.endswith("?="):
        try:
            return base64.b64decode(value[len("=?base64?") : -2], validate=True).decode("utf-8")
        except (ValueError, UnicodeDecodeError):
            return value
    return value


def _http_status_for_error(code: int) -> int:
    if code == METHOD_NOT_FOUND:
        return 404
    if code in (
        INVALID_PARAMS, HEADER_MISMATCH, MISSING_CLIENT_CAPABILITY, UNSUPPORTED_PROTOCOL_VERSION,
        INVALID_REQUEST, PARSE_ERROR,
    ):
        return 400
    return 500


class HTTPError(Exception):
    def __init__(self, status: int, code: int, message: str):
        super().__init__(message)
        self.status = status
        self.code = code


class MCPHTTPHandler(http.server.BaseHTTPRequestHandler):
    server_version = "photoctl-mcp"
    sys_version = ""
    protocol_version = "HTTP/1.1"
    # How long one read or write may wait. Tool calls run between reads.
    timeout = 30

    def log_message(self, format: str, *args: Any) -> None:  # noqa: A002
        # Request paths and parse errors may contain credentials sent by mistake.
        debug("http request completed")

    @property
    def endpoint(self) -> "MCPHTTPServer":
        return self.server  # type: ignore[return-value]

    def _field(self, name: str) -> str | None:
        """A header's value without the spaces HTTP allows around it. Python
        strips only the leading ones."""

        value = self.headers.get(name)
        return None if value is None else value.strip(" \t")

    def _send_json(self, status: int, payload: Any, headers: dict[str, str] | None = None) -> None:
        body = b"" if payload is None else json.dumps(payload, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
        self.send_response(status)
        if body:
            self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        for key, value in (headers or {}).items():
            self.send_header(key, value)
        self.end_headers()
        if body:
            self.wfile.write(body)

    def _send_error(self, status: int, code: int, message: str, *, request_id: Any = None, data: Any = None, headers: dict[str, str] | None = None) -> None:
        self._send_json(status, error_response(request_id, code, message, data=data), headers)

    def _reachable(self) -> bool:
        """Refuse public Funnel traffic and foreign Origin or Host headers.

        Funnel is checked here, not only at setup: turning it on later for
        the same port, for any other service, would put this endpoint online.
        """

        if self.headers.get(FUNNEL_HEADER):
            self._send_error(403, INVALID_REQUEST, "PhotoCTL does not answer through Tailscale Funnel")
            return False
        origin = self.headers.get("Origin")
        allowed = self.endpoint.allowed_hosts
        if origin and (origin.lower() == "null" or host_of(origin) not in allowed):
            self._send_error(403, INVALID_REQUEST, "Origin not allowed")
            return False
        host = host_of(self.headers.get("Host"))
        if host and host not in allowed:
            self._send_error(403, INVALID_REQUEST, "Host not allowed")
            return False
        return True

    def _gate(self) -> bool:
        if not self._reachable():
            return False
        scheme, _, credential = self.headers.get("Authorization", "").strip().partition(" ")
        # Bytes, not str: `compare_digest` raises on a str with any non-ASCII
        # character, and one such header dropped the connection with a
        # traceback instead of answering 401.
        presented = credential.strip().encode("utf-8")
        if scheme.lower() != "bearer" or not secrets.compare_digest(presented, self.endpoint.token.encode("utf-8")):
            self._send_error(401, INVALID_REQUEST, "Authentication required", headers={"WWW-Authenticate": f'Bearer realm="{SERVER_NAME}"'})
            return False
        return True

    def _read_body(self) -> bytes:
        if self.headers.get("Transfer-Encoding") or len(self.headers.get_all("Content-Length", [])) > 1:
            self.close_connection = True
            raise HTTPError(400, INVALID_REQUEST, "Ambiguous request framing")
        try:
            length = int(self.headers.get("Content-Length", "0"))
        except ValueError:
            self.close_connection = True
            raise HTTPError(400, INVALID_REQUEST, "Invalid Content-Length") from None
        if length < 0:
            # A negative size would read until the peer disconnects, without a cap.
            self.close_connection = True
            raise HTTPError(400, INVALID_REQUEST, "Invalid Content-Length")
        if length > HTTP_MAX_BODY:
            self.close_connection = True
            raise HTTPError(413, INVALID_REQUEST, "Request body too large")
        return self.rfile.read(length) if length else b""

    def do_GET(self) -> None:  # noqa: N802
        path = self.path.split("?", 1)[0].rstrip("/")
        if path in ("", HTTP_HEALTH_PATH):
            if not self._reachable():
                return
            # The version stays: the installer reads it to confirm a reload.
            self._send_json(200, {"ok": True, "name": SERVER_NAME, "version": SERVER_INFO["version"], "transport": "streamable-http", "protocolVersions": list(SUPPORTED_VERSIONS)})
            return
        if not self._gate():
            return
        transfer = TRANSFER_PATH.fullmatch(path)
        if transfer and transfer[1] == "downloads":
            self._send_file(transfer[2])
            return
        self._send_error(405, INVALID_REQUEST, "This endpoint offers no server-initiated stream; use POST", headers={"Allow": "POST, DELETE"})

    def _send_file(self, token: str) -> None:
        opened = self.endpoint.transfers.open_download(token)
        if opened is None:
            self._send_json(404, {"error": "There is no file at this address, or it changed or expired."})
            return
        entry, handle = opened
        with handle:
            self.send_response(200)
            self.send_header("Content-Type", entry.mime_type)
            self.send_header("Content-Length", str(entry.size))
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            self.wfile.flush()
            # Never more than the length promised above.
            self.connection.sendfile(handle, count=entry.size)

    def do_PUT(self) -> None:  # noqa: N802
        # Whatever is refused below, the body was not read: end the connection
        # so its bytes are not taken for the next request.
        self.close_connection = True
        if not self._gate():
            return
        transfer = TRANSFER_PATH.fullmatch(self.path)
        if not transfer or transfer[1] != "uploads":
            self._send_json(404, {"error": "This is not an upload address."})
            return
        lengths = self.headers.get_all("Content-Length", [])
        if self.headers.get("Transfer-Encoding") or len(lengths) != 1 or not re.fullmatch(r"\d{1,15}", lengths[0]):
            self._send_json(411, {"error": "Send one Content-Length and no Transfer-Encoding."})
            return
        status, message = self.endpoint.transfers.receive(transfer[2], int(lengths[0]), self.rfile)
        self._send_json(status, {"ok": status == 201, "message": message})

    def do_DELETE(self) -> None:  # noqa: N802
        if not self._gate():
            return
        session_id = self._field("Mcp-Session-Id")
        if not session_id:
            self._send_json(405, None, {"Allow": "POST"})
            return
        self._send_json(200 if self.endpoint.drop_session(session_id) else 404, None)

    def do_POST(self) -> None:  # noqa: N802
        if not self._gate():
            self.close_connection = True
            return
        try:
            raw = self._read_body()
        except HTTPError as exc:
            self._send_error(exc.status, exc.code, str(exc))
            return
        try:
            message = json.loads(raw.decode("utf-8"))
        except (ValueError, UnicodeDecodeError, RecursionError):
            self._send_error(400, PARSE_ERROR, "Parse error")
            return
        if self._is_modern(message):
            self._handle_modern(message)
        else:
            self._handle_legacy(message)

    def _is_modern(self, message: Any) -> bool:
        if self._field("MCP-Protocol-Version") == MODERN_VERSION:
            return True
        if not isinstance(message, dict):
            return False
        params = message.get("params")
        meta = params.get("_meta") if isinstance(params, dict) else None
        return isinstance(meta, dict) and (PROTOCOL_VERSION_META in meta or CLIENT_CAPABILITIES_META in meta)

    def _check_modern_headers(self, message: dict[str, Any]) -> None:
        params = message.get("params") if isinstance(message.get("params"), dict) else {}
        meta = params.get("_meta") if isinstance(params.get("_meta"), dict) else {}
        header_version = self._field("MCP-Protocol-Version")
        if header_version is None:
            raise HTTPError(400, HEADER_MISMATCH, "Header mismatch: MCP-Protocol-Version header is required")
        body_version = meta.get(PROTOCOL_VERSION_META)
        if body_version is None:
            raise HTTPError(400, INVALID_PARAMS, f"Modern MCP requests require {PROTOCOL_VERSION_META} in params._meta")
        if header_version != body_version:
            raise HTTPError(400, HEADER_MISMATCH, f"Header mismatch: MCP-Protocol-Version header {header_version!r} does not match the body's {body_version!r}")
        method = message.get("method")
        header_method = self._field("Mcp-Method")
        if header_method is None:
            raise HTTPError(400, HEADER_MISMATCH, "Header mismatch: Mcp-Method header is required")
        if header_method != method:
            raise HTTPError(400, HEADER_MISMATCH, f"Header mismatch: Mcp-Method header {header_method!r} does not match the body's {method!r}")
        if method in NAME_FIELDS:
            body_name = params.get(NAME_FIELDS[method])
            header_name = self._field("Mcp-Name")
            if header_name is None:
                raise HTTPError(400, HEADER_MISMATCH, "Header mismatch: Mcp-Name header is required")
            if _decode_header_value(header_name) != body_name:
                raise HTTPError(400, HEADER_MISMATCH, f"Header mismatch: Mcp-Name header {header_name!r} does not match the body's {body_name!r}")

    def _handle_modern(self, message: Any) -> None:
        if not isinstance(message, dict):
            self._send_error(400, INVALID_REQUEST, "Modern MCP requests are single JSON-RPC objects")
            return
        try:
            self._check_modern_headers(message)
        except HTTPError as exc:
            self._send_error(exc.status, exc.code, str(exc), request_id=message.get("id"))
            return
        headers = {"MCP-Protocol-Version": MODERN_VERSION}
        response = self.endpoint.stateless.handle(message)
        if response is None:
            self._send_json(202, None, headers)
            return
        status = _http_status_for_error(response["error"]["code"]) if "error" in response else 200
        self._send_json(status, response, headers)

    def _handle_legacy(self, message: Any) -> None:
        header_version = self._field("MCP-Protocol-Version")
        if header_version and header_version not in SUPPORTED_VERSIONS:
            self._send_error(400, UNSUPPORTED_PROTOCOL_VERSION, "Unsupported protocol version", data={"supported": list(LEGACY_VERSIONS), "requested": header_version})
            return
        headers: dict[str, str] = {}
        session_id = self._field("Mcp-Session-Id")
        if isinstance(message, dict) and message.get("method") == "initialize":
            session_id, dispatcher = self.endpoint.new_session()
            headers["Mcp-Session-Id"] = session_id
        elif session_id:
            dispatcher = self.endpoint.session(session_id)
            if dispatcher is None:
                self._send_error(404, INVALID_REQUEST, "Session not found; send initialize again")
                return
        else:
            dispatcher = self.endpoint.anonymous
        if isinstance(message, list):
            if not dispatcher.batch_allowed(message):
                self._send_json(400, batch_error(), headers)
                return
            responses = [item for item in map(dispatcher.handle, message) if item is not None]
            headers["MCP-Protocol-Version"] = dispatcher.legacy_version or LATEST_LEGACY_VERSION
            self._send_json(200 if responses else 202, responses or None, headers)
            return
        response = dispatcher.handle(message)
        headers["MCP-Protocol-Version"] = dispatcher.legacy_version or LATEST_LEGACY_VERSION
        if response is None or (isinstance(message, dict) and is_notification(message)):
            self._send_json(202, None, headers)
            return
        self._send_json(200, response, headers)


class MCPHTTPServer(http.server.ThreadingHTTPServer):
    daemon_threads = True

    def __init__(self, address: tuple[str, int], *, token: str, allowed_hosts: frozenset[str] = LOOPBACK_HOSTS, executor: Any = None):
        super().__init__(address, MCPHTTPHandler)
        from .executor import Executor

        self.token = token
        self.allowed_hosts = allowed_hosts
        self.executor = executor or Executor()
        self.transfers = FileTransfers()
        self._next_sweep = time.monotonic() + SWEEP_SECONDS
        self.stateless = self._dispatcher()
        self.anonymous = self._dispatcher()
        self._sessions: dict[str, Dispatcher] = {}
        self._slots = threading.BoundedSemaphore(MAX_CONNECTIONS)

    def service_actions(self) -> None:
        """Runs between connections: clear expired uploads on a quiet server too."""

        if time.monotonic() >= self._next_sweep:
            self._next_sweep = time.monotonic() + SWEEP_SECONDS
            # A cleanup that fails, such as on a deleted folder, must not stop the server.
            with suppress(OSError):
                self.transfers.sweep()

    def _dispatcher(self) -> Dispatcher:
        return Dispatcher(executor=self.executor, transport=HTTP, transfers=self.transfers)

    def process_request(self, request: Any, client_address: Any) -> None:
        # A tailnet peer without the token could otherwise hold open as
        # many threads as it liked.
        if not self._slots.acquire(blocking=False):
            self.shutdown_request(request)
            return
        try:
            super().process_request(request, client_address)
        except BaseException:
            self._slots.release()
            raise

    def process_request_thread(self, request: Any, client_address: Any) -> None:
        try:
            super().process_request_thread(request, client_address)
        finally:
            self._slots.release()

    def new_session(self) -> tuple[str, Dispatcher]:
        session_id = uuid.uuid4().hex
        dispatcher = self._dispatcher()
        self._sessions[session_id] = dispatcher
        return session_id, dispatcher

    def session(self, session_id: str) -> Dispatcher | None:
        return self._sessions.get(session_id)

    def drop_session(self, session_id: str) -> bool:
        return self._sessions.pop(session_id, None) is not None


def serve_http(config: dict[str, Any]) -> int:
    host = str(config.get("host") or "127.0.0.1")
    if host != "127.0.0.1":
        raise credentials.CredentialError("The HTTP endpoint must listen on 127.0.0.1.")
    port = int(config.get("port") or HTTP_DEFAULT_PORT)
    httpd = MCPHTTPServer((host, port), token=str(config["token"]), allowed_hosts=allowed_hosts_for(config))
    debug(f"streamable HTTP endpoint on http://{host}:{port}/ (bearer token required)")
    try:
        httpd.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        httpd.server_close()
        httpd.stateless.close()
        httpd.executor.close()
    return 0


def http_config_path() -> Path:
    return ensure_private_dir(config_dir()) / HTTP_CONFIG_FILENAME


def load_http_config(path: Path | None = None) -> dict[str, Any] | None:
    """Read metadata without accessing Keychain or changing an existing installation."""
    path = path or http_config_path()
    try:
        mode = path.lstat().st_mode
    except FileNotFoundError:
        return None
    if not stat.S_ISREG(mode):
        raise credentials.CredentialError("The endpoint config must be a regular file, not a symlink.")
    try:
        value = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        raise credentials.CredentialError("The endpoint config is unreadable. Restore it before configuring remote access.") from None
    if not isinstance(value, dict) or not (
        isinstance(value.get("token"), str) and value["token"] or value.get("tokenStorage") == "keychain"
    ):
        raise credentials.CredentialError("The endpoint config has no credential reference. Restore it before continuing.")
    port = value.get("port", HTTP_DEFAULT_PORT)
    if type(port) is not int or not 1 <= port <= 65535 or value.get("host", "127.0.0.1") != "127.0.0.1":
        raise credentials.CredentialError("The endpoint requires host 127.0.0.1 and a port from 1 to 65535.")
    return value


@contextmanager
def _config_lock(path: Path):
    """Serialize migration and rotation across CLI and service processes."""
    path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    descriptor = os.open(path.with_suffix(".lock"), os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW, 0o600)
    try:
        fcntl.flock(descriptor, fcntl.LOCK_EX)
        yield
    finally:
        os.close(descriptor)


def save_http_config(config: dict[str, Any], path: Path | None = None) -> Path:
    path = path or http_config_path()
    with _config_lock(path):
        return _save_http_config(config, path)


def _save_http_config(config: dict[str, Any], path: Path | None = None) -> Path:
    """Write metadata atomically, saving any supplied credential to Keychain first."""
    path = path or http_config_path()
    path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    if path.is_symlink():
        raise credentials.CredentialError("Refusing a symlink for the endpoint config.")
    stored = {key: value for key, value in config.items() if key != "token"}
    if "token" in config:
        credentials.write(path, config["token"])
    stored.update(version=2, tokenStorage="keychain")
    fd, temporary = tempfile.mkstemp(prefix=".mcp-http-", dir=path.parent)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            handle.write(json.dumps(stored, indent=2, ensure_ascii=False) + "\n")
            handle.flush()
            os.fsync(handle.fileno())
        os.replace(temporary, path)
    finally:
        if os.path.exists(temporary):
            os.unlink(temporary)
    return path


def ensure_http_config(*, port: int | None = None, path: Path | None = None) -> dict[str, Any]:
    path = path or http_config_path()
    with _config_lock(path):
        return _ensure_http_config(port=port, path=path)


def _ensure_http_config(*, port: int | None = None, path: Path) -> dict[str, Any]:
    if port is not None and (type(port) is not int or not 1 <= port <= 65535):
        raise credentials.CredentialError("The endpoint port must be from 1 to 65535.")
    path = path or http_config_path()
    config = load_http_config(path)
    if config is None:
        config = {"host": "127.0.0.1", "port": port or HTTP_DEFAULT_PORT,
                  "token": credentials.read(path) or secrets.token_urlsafe(32),
                  "createdAt": datetime.now().isoformat(timespec="seconds")}
    elif "token" not in config:
        token = credentials.read(path)
        if not token:
            raise credentials.CredentialError("The endpoint token is missing from Keychain. Restore the Keychain item before continuing.")
        config["token"] = token
    if port is not None:
        config["port"] = port
    config.setdefault("host", "127.0.0.1")
    config.setdefault("port", HTTP_DEFAULT_PORT)
    _save_http_config(config, path)
    return config


def rotate_http_token(path: Path | None = None) -> dict[str, Any]:
    path = path or http_config_path()
    with _config_lock(path):
        config = _ensure_http_config(path=path)
        config["token"] = secrets.token_urlsafe(32)
        config["rotatedAt"] = datetime.now().isoformat(timespec="seconds")
        _save_http_config(config, path)
        return config


def allowed_hosts_for(config: dict[str, Any]) -> frozenset[str]:
    hosts = set(LOOPBACK_HOSTS)
    tailscale = config.get("tailscale") if isinstance(config.get("tailscale"), dict) else {}
    if tailscale.get("hostname"):
        hosts.add(str(tailscale["hostname"]).lower())
    hosts.update(str(ip).lower() for ip in tailscale.get("ips") or [])
    hosts.update(str(extra).lower() for extra in config.get("allowedHosts") or [])
    return frozenset(hosts)


def http_health(config: dict[str, Any], *, timeout: float = 2.0) -> dict[str, Any]:
    url = f"http://{config.get('host', '127.0.0.1')}:{config.get('port', HTTP_DEFAULT_PORT)}{HTTP_HEALTH_PATH}"
    try:
        with urllib.request.urlopen(url, timeout=timeout) as response:  # noqa: S310
            payload = json.loads(response.read(65537).decode("utf-8"))
        valid = isinstance(payload, dict) and payload.get("ok") is True and payload.get("name") == SERVER_NAME
        return {"ok": valid, "version": payload.get("version") if isinstance(payload, dict) else None, "url": url}
    except (urllib.error.URLError, OSError, ValueError) as exc:
        return {"ok": False, "url": url, "error": str(getattr(exc, "reason", exc))}


def http_agent_plist_path() -> Path:
    directory = os.environ.get("PHOTOCTL_LAUNCH_AGENT_DIR")
    base = Path(directory).expanduser() if directory else Path.home() / "Library" / "LaunchAgents"
    return base / f"{HTTP_AGENT_LABEL}.plist"


def http_agent_log_path() -> Path:
    return Path.home() / "Library" / "Logs" / "PhotoCTL" / "mcp-http.log"


def http_agent_plist(launcher: Path) -> dict[str, Any]:
    return {
        "Label": HTTP_AGENT_LABEL,
        "ProgramArguments": [str(launcher), "mcp", "serve", "--http"],
        "RunAtLoad": True,
        "KeepAlive": True,
        "LimitLoadToSessionType": "Aqua",
        # Someone is waiting on every request. `Background` runs below all
        # other work, and a busy Mac then took a minute to answer.
        "ProcessType": "Interactive",
        "EnvironmentVariables": {
            "NO_COLOR": "1",
            "PATH": "/usr/local/bin:/usr/bin:/bin",
            # launchd does not pass the user's own, or XDG_CONFIG_HOME.
            "PHOTOCTL_CONFIG_DIR": str(config_dir()),
        },
        "StandardOutPath": str(http_agent_log_path()),
        "StandardErrorPath": str(http_agent_log_path()),
    }


def http_agent_status() -> dict[str, Any]:
    plist = http_agent_plist_path()
    status = {"label": HTTP_AGENT_LABEL, "plist": str(plist), "installed": plist.is_file(), "loaded": False, "running": False}
    try:
        result = subprocess.run(["/bin/launchctl", "print", f"{launch_agents.domain()}/{HTTP_AGENT_LABEL}"], capture_output=True, text=True, timeout=8, check=False)
    except (OSError, subprocess.TimeoutExpired):
        return status
    if result.returncode == 0:
        status["loaded"] = True
        status["running"] = "pid = " in result.stdout
        for line in result.stdout.splitlines():
            key, _, value = line.strip().partition(" = ")
            if key == "pid" and value.isdigit():
                status["pid"] = int(value)
                break
    return status


def install_http_agent(launcher: Path) -> dict[str, Any]:
    plist = http_agent_plist_path()
    plist.parent.mkdir(parents=True, exist_ok=True)
    http_agent_log_path().parent.mkdir(parents=True, exist_ok=True)
    plist.write_bytes(plistlib.dumps(http_agent_plist(launcher), sort_keys=False))
    plist.chmod(0o644)
    try:
        launch_agents.bootstrap(HTTP_AGENT_LABEL, plist)
    except launch_agents.LaunchAgentError as exc:
        return {"ok": False, "error": str(exc), "plist": str(plist)}
    return {"ok": True, "plist": str(plist)}


def remove_http_agent() -> dict[str, Any]:
    plist = http_agent_plist_path()
    launch_agents.bootout(HTTP_AGENT_LABEL)
    existed = plist.is_file()
    if existed:
        plist.unlink()
    return {"ok": True, "plist": str(plist), "removed": existed}


def restart_http_agent() -> bool:
    """Restart the endpoint under the LaunchAgent this version defines.

    An upgrade calls this, so the service picks up a changed definition as
    well as the new client code. The launcher stays the one it was installed
    with.
    """
    try:
        launcher = plistlib.loads(http_agent_plist_path().read_bytes())["ProgramArguments"][0]
    except (OSError, ValueError, LookupError, TypeError):
        return False
    return bool(install_http_agent(Path(str(launcher)))["ok"])
