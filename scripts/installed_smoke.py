#!/usr/bin/env python3
"""Read-only verification of the installed PhotoCTL surface.

Never requests a live Photos grant. Checks the installed layout and the
shape of the installed command's doctor JSON.
"""

from __future__ import annotations

import argparse
import json
import os
import stat
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))

from photoctl import BUNDLE_IDENTIFIER, LAUNCH_AGENT_LABEL, PROTOCOL_VERSION  # noqa: E402
from photoctl.paths import cli_path, host_app_path, host_executable_path, launch_agent_path, support_dir  # noqa: E402


def _ok(name: str, detail: str) -> dict:
    return {"name": name, "status": "ok", "detail": detail}


def _fail(name: str, detail: str) -> dict:
    return {"name": name, "status": "fail", "detail": detail}


def run() -> dict:
    checks = []
    binary = cli_path()
    if binary.is_file() and os.access(binary, os.X_OK):
        checks.append(_ok("cli", str(binary)))
    else:
        checks.append(_fail("cli", f"missing {binary}"))

    app = host_app_path()
    exe = host_executable_path()
    if exe.is_file():
        checks.append(_ok("host_app", str(app)))
    else:
        checks.append(_fail("host_app", f"missing {exe}"))

    plist = launch_agent_path()
    if plist.is_file():
        checks.append(_ok("launch_agent", f"{LAUNCH_AGENT_LABEL} {plist}"))
    else:
        checks.append(_fail("launch_agent", f"missing {plist}"))

    support = support_dir()
    if support.is_dir():
        mode = stat.S_IMODE(support.stat().st_mode)
        checks.append(_ok("support_dir", f"{support} {oct(mode)}") if mode == 0o700 else _fail("support_dir", f"{support} mode {oct(mode)}"))
    else:
        checks.append(_fail("support_dir", f"missing {support}"))

    argv = [str(binary), "doctor", "--for-agent", "--json"] if binary.is_file() else [sys.executable, "-m", "photoctl", "doctor", "--for-agent", "--json"]
    try:
        completed = subprocess.run(argv, capture_output=True, text=True, timeout=20, check=False)
        payload = json.loads(completed.stdout or "{}")
        required = {"ok", "access", "capabilityHost", "library", "commandScope"}
        missing = sorted(required - set(payload))
        host = payload.get("capabilityHost") if isinstance(payload.get("capabilityHost"), dict) else {}
        app_info = host.get("app") if isinstance(host.get("app"), dict) else {}
        perms = host.get("permissions") if isinstance(host.get("permissions"), dict) else {}
        access = payload.get("access") if isinstance(payload.get("access"), dict) else {}
        shape_ok = (
            not missing
            and isinstance(access.get("effective"), dict)
            and "available" in host
            and "installed" in host
            and "ready" in host
            and "fullReady" in host
            and "protocolVersion" in host
            and "path" in app_info
            and "bundleIdentifier" in app_info
            and "photos" in perms
            and isinstance(payload.get("library"), dict)
            and {"accessLevel", "limited", "cloudIdentifierAvailable"} <= set(payload["library"])
            and payload.get("commandScope", {}).get("hosted")
        )
        if shape_ok:
            checks.append(_ok("doctor_shape", f"protocol {host.get('protocolVersion')}/{PROTOCOL_VERSION} bundle {app_info.get('bundleIdentifier') or BUNDLE_IDENTIFIER}"))
        else:
            checks.append(_fail("doctor_shape", f"missing {missing} or incomplete host/library fields"))
    except Exception as exc:  # noqa: BLE001
        checks.append(_fail("doctor_shape", str(exc)))

    failures = [check for check in checks if check["status"] == "fail"]
    return {"ok": not failures, "checks": checks, "failures": len(failures)}


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--json", action="store_true")
    args = parser.parse_args()
    payload = run()
    if args.json:
        print(json.dumps(payload, indent=2))
    else:
        for check in payload["checks"]:
            print(f"[{check['status']}] {check['name']}: {check['detail']}")
    return 0 if payload["ok"] else 1


if __name__ == "__main__":
    raise SystemExit(main())
