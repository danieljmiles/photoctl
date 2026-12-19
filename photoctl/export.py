"""`photoctl export`: copy an asset's files out of Photos into a folder.

Writing a new file is not a change to the Photos library, and nothing
here touches the library. For each file:

1. This process creates a hidden temporary file in the destination
   folder (`O_EXCL`, `O_NOFOLLOW`), so it never opens an existing path.
2. The open file travels to the Capability Host over the socket. The host
   streams the resource from Photos into it and hashes it on the way. It
   never opens a path of its own, so it needs no access to the folder.
3. Only when the host reports success and the size on disk matches does
   the file take its final name, with a rename that refuses to replace
   anything (`RENAME_EXCL`).

A failure, a refusal, or an interruption removes the temporary file.
"""

from __future__ import annotations

import ctypes
import errno
import os
import re
import secrets
import shutil
from pathlib import Path
from typing import Any, Callable

from .broker import HostedBrokerError, request_export

ROLES = ("original", "edited", "live", "raw")
ALL = "all"
DEFAULT_TIMEOUT = 600
MAX_TIMEOUT = 3600

#: Codes that mean the asset has no such file, as opposed to a failure.
UNAVAILABLE_CODES = frozenset({"resource_unavailable", "cloud_only"})

Requester = Callable[..., dict[str, Any]]


class ExportArgumentError(ValueError):
    """The command line asked for something export cannot do."""


def parse_roles(values: list[str] | None) -> tuple[list[str], bool]:
    """The roles to export, in a fixed order, and whether `all` asked for
    them. `all` exports what the asset has and skips what it lacks."""

    requested: list[str] = []
    for value in values or ["original"]:
        requested += [part.strip().lower() for part in str(value).split(",") if part.strip()]
    if not requested:
        requested = ["original"]
    unknown = sorted(set(requested) - {*ROLES, ALL})
    if unknown:
        raise ExportArgumentError(
            f"Invalid resource: {', '.join(unknown)}. Expected original, edited, live, raw, or all."
        )
    if ALL in requested:
        return list(ROLES), True
    return [role for role in ROLES if role in requested], False


def export_asset(
    token: str,
    destination: Path,
    roles: list[str],
    *,
    optional: bool = False,
    allow_network: bool = False,
    timeout: float = DEFAULT_TIMEOUT,
    request: Requester = request_export,
) -> dict[str, Any]:
    """Export `roles` of one asset into `destination` and report each file.

    With `optional`, a role the asset does not have is `skipped` rather than
    `unavailable`: `--resource all` asks for what exists, not for all four.
    """

    created = _prepare(destination)
    items: list[dict[str, Any]] = []
    try:
        for role in roles:
            items.append(
                _export_one(
                    token,
                    role,
                    destination,
                    optional=optional and role != "original",
                    allow_network=allow_network,
                    timeout=timeout,
                    request=request,
                )
            )
    finally:
        # Leave no empty folder behind for an export that wrote nothing,
        # including one interrupted halfway, and none of the parents it
        # made either.
        if created is not None and not any(item["status"] == "exported" for item in items):
            folder = destination
            while True:
                try:
                    folder.rmdir()
                except OSError:
                    break
                if folder == created:
                    break
                folder = folder.parent
    exported = sum(1 for item in items if item["status"] == "exported")
    return {
        "asset": str(token),
        "destination": str(destination),
        "items": items,
        "count": len(items),
        "exported": exported,
        "skipped": sum(1 for item in items if item["status"] == "skipped"),
        "failed": sum(1 for item in items if item["status"] in {"failed", "unavailable"}),
    }


#: An MCP export is refused while the destination volume has less free.
MIN_FREE_BYTES = 1024**3


def mcp_destination(destination: str, folders: list[str]) -> str:
    """The folder an MCP export may write to, with symlinks resolved.

    An AI app, or anyone holding the remote token, picks the destination,
    so it has to sit inside a folder the user allowed (`folders`), and the
    disk must keep room to spare. The CLI's own `export` has no such limit.
    """

    # The docs write the default folder as `~/Pictures/PhotoCTL`, and the
    # server runs as the user, so `~` is that user's home.
    destination = os.path.expanduser(destination)
    if not destination.startswith("/"):
        # The server's working directory is wherever the AI app started it.
        raise ExportArgumentError("destination must be an absolute path")
    resolved = os.path.realpath(destination)
    if allowed_folder(resolved, folders) is None:
        allowed = ", ".join(folders) or "none"
        raise ExportArgumentError(
            f"{destination} is outside the folders MCP exports may use ({allowed}). "
            "Export into one of them, or ask the user to allow another folder by running "
            "`photoctl mcp export-folders add <folder>` in Terminal."
        )
    existing = Path(resolved)
    while not os.path.exists(existing):
        existing = existing.parent
    if shutil.disk_usage(existing).free < MIN_FREE_BYTES:
        raise ExportArgumentError(f"Less than 1 GB is free on the volume that holds {resolved}. Nothing was exported.")
    return resolved


def allowed_folder(resolved: str, folders: list[str]) -> str | None:
    """The allowed folder that holds `resolved`, a path without symlinks."""

    roots = [os.path.realpath(os.path.expanduser(folder)) for folder in folders]
    return next((root for root in roots if os.path.commonpath([root, resolved]) == root), None)


def _prepare(destination: Path) -> Path | None:
    """Make sure `destination` is a folder. Returns the highest folder this
    call created, or None when it created none."""

    # os.path, because Path.exists() raises inside a folder this account cannot open.
    if os.path.exists(destination):
        if not destination.is_dir():
            raise ExportArgumentError("--out must be a folder, not a file.")
        return None
    highest = destination
    while not os.path.exists(highest.parent):
        highest = highest.parent
    try:
        destination.mkdir(parents=True)
    except OSError as error:
        raise ExportArgumentError(f"Could not create {destination}: {error.strerror or error}.") from error
    return highest


def _export_one(
    token: str,
    role: str,
    destination: Path,
    *,
    optional: bool,
    allow_network: bool,
    timeout: float,
    request: Requester,
) -> dict[str, Any]:
    result: dict[str, Any] = {"role": role}
    temporary = destination / f".photoctl-export-{secrets.token_hex(6)}.partial"
    flags = os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW | getattr(os, "O_CLOEXEC", 0)
    try:
        # Owner-only: an export can land in a folder other people can read.
        descriptor = os.open(temporary, flags, 0o600)
    except OSError as error:
        return {**result, "status": "failed", "code": "export_failed", "message": f"Could not create a file in {destination}: {error.strerror or error}."}
    keep = False
    try:
        try:
            response = request(token, role, descriptor, allow_network=allow_network, timeout=timeout)
        except HostedBrokerError as error:
            if error.code == "resource_unavailable" and optional:
                return {**result, "status": "skipped", "code": error.code, "message": error.message}
            status = "unavailable" if error.code in UNAVAILABLE_CODES else "failed"
            return {**result, "status": status, "code": error.code, "message": error.message}
        try:
            written = os.fstat(descriptor)
            named = os.lstat(temporary)
        except OSError as error:
            return {**result, "status": "failed", "code": "export_failed", "message": f"Could not check the file: {error.strerror or error}."}
        size = written.st_size
        # The rename goes by name. In a folder someone else can write to,
        # that name could now be a different file: never publish that one.
        if (named.st_dev, named.st_ino) != (written.st_dev, written.st_ino):
            return {**result, "status": "failed", "code": "export_failed", "message": f"The temporary file in {destination} was replaced while exporting."}
        if size != response.get("bytes"):
            return {
                **result,
                "status": "failed",
                "code": "export_failed",
                "message": f"The host reported {response.get('bytes')} bytes and the file holds {size}.",
            }
        final = destination / final_name(role, response)
        try:
            rename_exclusive(temporary, final)
        except FileExistsError:
            return {
                **result,
                "status": "failed",
                "code": "destination_exists",
                "message": f"{final} already exists. PhotoCTL never replaces a file; choose another folder.",
            }
        except OSError as error:
            # A name too long for the volume, a volume that went away: the
            # file stays unnamed and is removed, and the next role still runs.
            return {
                **result,
                "status": "failed",
                "code": "export_failed",
                "message": f"Could not name the file {final.name}: {error.strerror or error}.",
            }
        keep = True
        return {
            **result,
            "status": "exported",
            "id": response.get("id"),
            "localIdentifier": response.get("localIdentifier"),
            "type": response.get("type"),
            "uti": response.get("uti"),
            "path": str(final),
            "filename": final.name,
            "bytes": response.get("bytes"),
            "sha256": response.get("sha256"),
        }
    finally:
        os.close(descriptor)
        if not keep:
            try:
                os.unlink(temporary)
            except FileNotFoundError:
                pass


def final_name(role: str, response: dict[str, Any]) -> str:
    """The exported file's name: the resource's own filename, except an
    edit, which Photos calls `FullSizeRender` and PhotoCTL names after the
    asset with ` (edited)`."""

    resource = safe_filename(str(response.get("resourceFilename") or ""))
    if role != "edited":
        return _fit(resource or f"asset-{response.get('id')}")
    original = safe_filename(str(response.get("assetFilename") or "")) or f"asset-{response.get('id')}"
    stem = original.rsplit(".", 1)[0] if "." in original else original
    extension = resource.rsplit(".", 1)[1] if "." in resource else ""
    return _fit(f"{stem} (edited){'.' + extension if extension else ''}")


#: Path separators, and control characters (C0, DEL, C1) that would
#: reach a terminal printing the name.
_UNSAFE_CHARACTERS = re.compile(r"[/:\x00-\x1f\x7f-\x9f]")
#: The longest file name APFS and HFS+ take, in UTF-8 bytes.
MAX_NAME_BYTES = 255


def safe_filename(name: str) -> str:
    """A name that stays inside the destination folder: no separators or
    control characters, and no leading dots or spaces, in any mix, that
    would hide it or climb out of the folder."""

    cleaned = _UNSAFE_CHARACTERS.sub("_", name)
    return re.sub(r"^[\s.]+", "", cleaned).strip()


def _fit(name: str) -> str:
    """`name` cut to MAX_NAME_BYTES, keeping a short extension."""

    if len(name.encode("utf-8")) <= MAX_NAME_BYTES:
        return name
    stem, dot, extension = name.rpartition(".")
    if not dot or len(extension.encode("utf-8")) > 16:
        stem, extension = name, ""
    suffix = f".{extension}" if extension else ""
    room = MAX_NAME_BYTES - len(suffix.encode("utf-8"))
    return stem.encode("utf-8")[:room].decode("utf-8", errors="ignore").rstrip() + suffix


_RENAME_EXCL = 0x00000004
_libc = ctypes.CDLL(None, use_errno=True)


def rename_exclusive(source: Path, target: Path) -> None:
    """Rename without ever replacing `target`. Raises FileExistsError when
    anything, a dangling symlink included, already has that name."""

    renamex = getattr(_libc, "renamex_np", None)
    if renamex is not None:
        if renamex(os.fsencode(source), os.fsencode(target), ctypes.c_uint(_RENAME_EXCL)) == 0:
            return
        code = ctypes.get_errno()
        if code == errno.EEXIST:
            raise FileExistsError(code, os.strerror(code), str(target))
        if code not in {errno.ENOTSUP, errno.EINVAL}:
            raise OSError(code, os.strerror(code), str(target))
    # A volume without RENAME_EXCL. A hard link refuses an existing name too.
    try:
        os.link(source, target)
        os.unlink(source)
        return
    except OSError as error:
        if error.errno not in {errno.ENOTSUP, errno.EPERM, errno.EOPNOTSUPP}:
            raise
    # No hard links either (exFAT, most SD cards and external drives).
    # Claim the name with an exclusive create, which every volume honors,
    # then rename over that empty placeholder, which is ours.
    placeholder = os.open(target, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
    os.close(placeholder)
    try:
        os.rename(source, target)
    except OSError:
        os.unlink(target)
        raise


def human_lines(payload: dict[str, Any]) -> list[str]:
    lines = []
    for item in payload["items"]:
        if item["status"] == "exported":
            lines.append(f"exported\t{item['role']}\t{item['path']}\t{item['bytes']} bytes\tsha256 {item['sha256']}")
        else:
            lines.append(f"{item['status']}\t{item['role']}\t{item.get('message', '')}")
    return lines


__all__ = [
    "ALL",
    "DEFAULT_TIMEOUT",
    "ExportArgumentError",
    "MAX_TIMEOUT",
    "ROLES",
    "allowed_folder",
    "export_asset",
    "final_name",
    "human_lines",
    "mcp_destination",
    "parse_roles",
    "rename_exclusive",
    "safe_filename",
]
