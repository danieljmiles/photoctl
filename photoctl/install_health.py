"""Bounded service checks used by the installer before reporting success."""

from __future__ import annotations

import time

from . import VERSION
from .broker import HOST_TIMEOUT_CODE, status as host_status
from .mcp.http_transport import (
    http_agent_status,
    http_health,
    load_http_config,
    restart_http_agent,
)


def wait_for_host(*, timeout: float = 25) -> None:
    """Require a working transport, without requiring or requesting Photos access."""
    deadline = time.monotonic() + timeout
    while True:
        status = host_status(timeout=1)
        if status.get("available"):
            return
        crashing = status.get("launchAgent", {}).get("crashLoop")
        if crashing or time.monotonic() >= deadline:
            if status.get("errorCode") == HOST_TIMEOUT_CODE and not crashing:
                raise RuntimeError(
                    "Its background app did not answer. If your photo library is on an external drive, connect the drive. "
                    "Open Photos to check that the library loads, then run the installer again."
                )
            raise RuntimeError(status.get("error") or "The new Capability Host did not respond.")
        time.sleep(0.25)


def reload_endpoint(*, timeout: float = 25) -> None:
    """Reload an existing endpoint and verify it serves the installed version."""
    before = http_agent_status()
    if not before["loaded"]:
        return
    config = load_http_config()
    if config is None or not restart_http_agent():
        raise RuntimeError("Could not restart the existing MCP endpoint.")
    deadline = time.monotonic() + timeout
    while True:
        after = http_agent_status()
        health = http_health(config, timeout=1)
        if (after.get("pid") and after["pid"] != before.get("pid")
                and health["ok"] and health.get("version") == VERSION):
            print("Restarted and verified the MCP endpoint for your other devices.")
            return
        if time.monotonic() >= deadline:
            raise RuntimeError("The MCP endpoint did not respond with the installed version.")
        time.sleep(0.25)
