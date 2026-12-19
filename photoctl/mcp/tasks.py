"""Long tool calls as tasks (MCP's `io.modelcontextprotocol/tasks`).

A call from an app that supports tasks runs on its own thread. If it has not
finished after a few seconds, the app gets a task handle instead of waiting,
and asks for the result with `tasks/get`.

Tasks live in this process. The HTTP endpoint keeps running between calls; a
stdio server ends with the AI app that started it, and its tasks end with it.
"""

from __future__ import annotations

import secrets
import threading
import time
from datetime import datetime, timezone
from typing import Any, Callable

from ..broker import RequestCancelled
from .jsonrpc import INTERNAL_ERROR, INVALID_PARAMS, JsonRpcError

#: How long a call may run before it becomes a task.
TASK_AFTER_SECONDS = 5.0
#: How long a task can be asked about, from its start. Longer than the longest
#: export: four files at ten minutes each.
TASK_TTL_SECONDS = 2 * 60 * 60
POLL_INTERVAL_MS = 2_000
#: Past this many running, a call waits for its result instead.
MAX_RUNNING = 16
CLOSE_WAIT_SECONDS = 2.0

INTERNAL_MESSAGE = "Internal error. Call photoctl_doctor and follow its fix."


def _timestamp(seconds: float) -> str:
    return datetime.fromtimestamp(seconds, tz=timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.%fZ")


class Call:
    """One tool call on its own thread."""

    def __init__(self, title: str, work: Callable[[], dict[str, Any]], cancel: threading.Event):
        self.id = secrets.token_urlsafe(24)
        self.created = self.updated = time.time()
        self.title = title
        self.cancel = cancel
        self.status = "working"
        self._done = threading.Event()
        self._result: dict[str, Any] | None = None
        self._error: JsonRpcError | None = None
        self._cancelled: RequestCancelled | None = None
        threading.Thread(target=self._run, args=(work,), name="photoctl-mcp-call", daemon=True).start()

    def _run(self, work: Callable[[], dict[str, Any]]) -> None:
        status = "failed"
        try:
            self._result = work()
            status = "completed"
        except RequestCancelled as exc:
            self._cancelled = exc
            status = "cancelled"
        except JsonRpcError as exc:
            self._error = exc
        except BaseException:  # noqa: BLE001
            # The message can name local paths, and a remote caller reads it.
            self._error = JsonRpcError(INTERNAL_ERROR, INTERNAL_MESSAGE)
        self.updated = time.time()
        self.status = status
        self._done.set()

    def wait(self, timeout: float | None = None) -> bool:
        return self._done.wait(timeout)

    def outcome(self) -> dict[str, Any]:
        """The finished call's result, or the error it raised."""

        if self._cancelled is not None:
            raise self._cancelled
        if self._error is not None:
            raise self._error
        return self._result or {}

    def fields(self) -> dict[str, Any]:
        status = self.status
        messages = {
            "working": f"{self.title} is running.",
            "completed": f"{self.title} finished.",
            "cancelled": f"{self.title} was cancelled.",
        }
        return {
            "taskId": self.id,
            "status": status,
            "statusMessage": messages.get(status) or str(self._error),
            "createdAt": _timestamp(self.created),
            "lastUpdatedAt": _timestamp(self.updated),
            "ttlMs": TASK_TTL_SECONDS * 1000,
            "pollIntervalMs": POLL_INTERVAL_MS,
        }

    def detail(self) -> dict[str, Any]:
        """What `tasks/get` answers: the fields, and the outcome once there is one."""

        fields = self.fields()
        if fields["status"] == "completed":
            fields["result"] = {"resultType": "complete", **(self._result or {})}
        elif fields["status"] == "failed" and self._error is not None:
            fields["error"] = {"code": self._error.code, "message": str(self._error)}
        return fields


class TaskStore:
    def __init__(self) -> None:
        self._lock = threading.Lock()
        self._calls: dict[str, Call] = {}
        self._closed = False

    def add(self, call: Call) -> bool:
        """Keep a running call as a task. False when it should just be waited for."""

        with self._lock:
            old = time.time() - TASK_TTL_SECONDS
            for key in [key for key, kept in self._calls.items() if kept.created < old and kept.status != "working"]:
                del self._calls[key]
            running = sum(1 for kept in self._calls.values() if kept.status == "working")
            if self._closed or running >= MAX_RUNNING:
                return False
            self._calls[call.id] = call
            return True

    def get(self, task_id: Any) -> Call:
        with self._lock:
            call = self._calls.get(task_id) if isinstance(task_id, str) else None
        if call is None:
            raise JsonRpcError(INVALID_PARAMS, "Unknown task. It expired, or the server that ran it stopped.")
        return call

    def close(self) -> None:
        """The client is gone. Nobody can ask for these results any more."""

        with self._lock:
            self._closed = True
            calls = list(self._calls.values())
        for call in calls:
            call.cancel.set()
        # Let them delete the files they were reading before the process ends.
        deadline = time.monotonic() + CLOSE_WAIT_SECONDS
        for call in calls:
            call.wait(max(0.0, deadline - time.monotonic()))
