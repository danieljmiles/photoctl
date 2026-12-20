"""`photoctl match`: is this file already in the Photos library?

Reading a file is not a change to the library, and nothing here imports it.
The search narrows in three steps:

1. Read the file's size, SHA-256, and capture date. The date comes from the
   EXIF or QuickTime metadata inside the file.
2. Ask the Capability Host for the assets taken around that time. Without an
   exact match there, ask for the assets with the file's name. The host reads
   names 2,000 assets at a time, so only `full` looks past the newest ones.
3. Compare sizes. When an asset's file has the same size, the host copies it
   to a temporary file and reports its SHA-256.

`exact` means the bytes are identical. `possible` means something weaker
agrees, and `reason` says what. This process parses the file itself, so an
untrusted image never reaches the host, which holds the Photos permission.
"""

from __future__ import annotations

import hashlib
import os
import re
import shutil
import stat
import struct
import tempfile
import unicodedata
from dataclasses import dataclass
from datetime import datetime, timedelta, timezone
from pathlib import Path
from typing import Any, BinaryIO, Callable

from .broker import HostedBrokerError, request_export, run_hosted

#: How much of a file is read to find its EXIF block, from each end.
EXIF_SCAN_BYTES = 4 * 1024 * 1024
#: The largest QuickTime index (`moov`) read into memory.
MAX_MOOV_BYTES = 64 * 1024 * 1024
#: Assets compared at most. A day of heavy shooting is well under this.
MAX_CANDIDATES = 2_000
MAX_NAME_MATCHES = 10
PAGE = 500
LOOKUP_BATCH = 50
HASH_TIMEOUT = 600
#: Free space to keep when the host copies an asset's file to compare it.
MIN_FREE_BYTES = 1024**3

#: Which `export` role reads each kind of file an asset can have.
ROLE_FOR_TYPE = {
    "photo": "original",
    "video": "original",
    "audio": "original",
    "fullSizePhoto": "edited",
    "fullSizeVideo": "edited",
    "pairedVideo": "live",
    "alternatePhoto": "raw",
}


class MatchInputError(ValueError):
    """The file cannot be compared: missing, unreadable, empty, or a folder."""


@dataclass(frozen=True)
class Capture:
    """When a file says it was taken."""

    moment: datetime
    #: False when the file gives a local time without a zone, or a video's
    #: save time. The library is then searched a day either side.
    precise: bool


# ── The file ────────────────────────────────────────────────────────────────


def _open(path: Path, name: str) -> BinaryIO:
    try:
        # O_NONBLOCK: opening a named pipe must fail below, not wait for a writer.
        descriptor = os.open(path, os.O_RDONLY | os.O_NONBLOCK | getattr(os, "O_CLOEXEC", 0))
    except OSError as error:
        raise MatchInputError(f"Could not read {name}: {error.strerror or error}.") from error
    if not stat.S_ISREG(os.fstat(descriptor).st_mode):
        os.close(descriptor)
        raise MatchInputError(f"{name} is not a file.")
    return os.fdopen(descriptor, "rb")


def read_capture(handle: BinaryIO, size: int) -> Capture | None:
    """The capture date inside a photo or video, or None when it has none."""

    capture = _read_capture(handle, size)
    # Placeholders such as year 1 or 9999, which also leave no room for a margin.
    return capture if capture and 1800 <= capture.moment.year <= 2200 else None


def _read_capture(handle: BinaryIO, size: int) -> Capture | None:
    handle.seek(0)
    head = handle.read(EXIF_SCAN_BYTES)
    if head[4:8] in (b"ftyp", b"moov", b"wide", b"mdat", b"free", b"skip"):
        movie = _movie_capture(handle, size)
        if movie is not None:
            return movie
    if head[:4] in (b"II*\x00", b"MM\x00*"):
        # TIFF, and the RAW formats built on it (DNG, NEF, ARW, CR2).
        return _exif_capture(head)
    found = _exif_in(head)
    if found is None and size > len(head):
        handle.seek(max(len(head), size - EXIF_SCAN_BYTES))
        found = _exif_in(handle.read(EXIF_SCAN_BYTES))
    return found


#: JPEG and HEIC put `Exif\0\0` in front of the TIFF block; PNG's chunk is `eXIf`.
_EXIF_START = re.compile(rb"(?:Exif\x00\x00|eXIf)(?=II\*\x00|MM\x00\*)")


def _exif_in(data: bytes) -> Capture | None:
    for start in _EXIF_START.finditer(data):
        capture = _exif_capture(data[start.end() :])
        if capture is not None:
            return capture
    return None


def _exif_capture(tiff: bytes) -> Capture | None:
    """DateTimeOriginal from a TIFF block, with its zone when it has one."""

    order = "<" if tiff[:2] == b"II" else ">"
    try:
        (first,) = struct.unpack_from(f"{order}I", tiff, 4)
        pointer = _tags(tiff, order, first).get(0x8769)
        if pointer is None:
            return None
        exif = _tags(tiff, order, struct.unpack(f"{order}I", pointer[:4])[0])
        taken = exif.get(0x9003)
        if taken is None:
            return None
        local = datetime.strptime(taken.split(b"\x00", 1)[0].decode("ascii"), "%Y:%m:%d %H:%M:%S")
    except (struct.error, ValueError, UnicodeDecodeError):
        return None
    zone = exif.get(0x9011, b"").split(b"\x00", 1)[0]
    parts = re.fullmatch(rb"([+-])(\d\d):(\d\d)", zone)
    try:
        if parts:
            offset = timedelta(hours=int(parts[2]), minutes=int(parts[3]))
            return Capture(local.replace(tzinfo=timezone(-offset if parts[1] == b"-" else offset)), True)
        # Photos reads a time without a zone in the Mac's own zone.
        return Capture(local.astimezone(), False)
    except (ValueError, OverflowError, OSError):
        return None


_TAG_SIZES = {1: 1, 2: 1, 3: 2, 4: 4, 7: 1}


def _tags(tiff: bytes, order: str, offset: int) -> dict[int, bytes]:
    """One TIFF directory as raw bytes per tag. Raises struct.error past the end."""

    (count,) = struct.unpack_from(f"{order}H", tiff, offset)
    tags: dict[int, bytes] = {}
    for index in range(min(count, 512)):
        at = offset + 2 + index * 12
        tag, kind, items = struct.unpack_from(f"{order}HHI", tiff, at)
        length = _TAG_SIZES.get(kind, 0) * items
        if not 0 < length <= 256:
            continue
        if length > 4:
            (at_value,) = struct.unpack_from(f"{order}I", tiff, at + 8)
            tags[tag] = tiff[at_value : at_value + length]
        else:
            tags[tag] = tiff[at + 8 : at + 12]
    return tags


_QUICKTIME_DATE = re.compile(rb"\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d[+-]\d\d:?\d\d")
_QUICKTIME_EPOCH = datetime(1904, 1, 1, tzinfo=timezone.utc)


def _movie_capture(handle: BinaryIO, size: int) -> Capture | None:
    """The date in a MOV or MP4. Apple cameras write `creationdate` with a
    zone. Other files have only the movie header, often the time recording
    stopped."""

    moov = _movie_index(handle, size)
    if moov is None:
        return None
    try:
        dated = _QUICKTIME_DATE.search(moov)
        if dated:
            return Capture(datetime.fromisoformat(dated[0].decode("ascii")), True)
        header = moov.find(b"mvhd")
        if header < 0:
            return None
        version = moov[header + 4]
        (seconds,) = struct.unpack_from(">Q" if version == 1 else ">I", moov, header + 8)
        if not seconds:
            return None
        return Capture(_QUICKTIME_EPOCH + timedelta(seconds=seconds), False)
    except (struct.error, ValueError, OverflowError, IndexError):
        return None


def _movie_index(handle: BinaryIO, size: int) -> bytes | None:
    at = 0
    for _ in range(64):
        handle.seek(at)
        header = handle.read(16)
        if len(header) < 8:
            return None
        (length,) = struct.unpack_from(">I", header)
        if length == 1 and len(header) == 16:
            (length,) = struct.unpack_from(">Q", header, 8)
        elif length == 0:
            length = size - at
        if length < 8:
            return None
        if header[4:8] == b"moov":
            handle.seek(at)
            return handle.read(min(length, MAX_MOOV_BYTES))
        at += length
    return None


# ── The library ─────────────────────────────────────────────────────────────


def match_file(
    path: Path,
    *,
    name: str | None = None,
    allow_network: bool = False,
    full: bool = False,
    run: Callable[[list[str]], Any] = run_hosted,
    export: Callable[..., dict[str, Any]] = request_export,
) -> dict[str, Any]:
    """Compare one file with the library. `name` stands in for the file's own
    name when the file is an uploaded copy."""

    name = name or path.name
    with _open(path, name) as handle:
        size = os.fstat(handle.fileno()).st_size
        if size == 0:
            raise MatchInputError(f"{name} is empty.")
        digest = hashlib.file_digest(handle, "sha256").hexdigest()
        capture = read_capture(handle, size)

    notes: list[str] = []
    matches: list[dict[str, Any]] = []
    compared: set[int] = set()
    named = unsized = 0

    def compare(ids: list[int]) -> None:
        nonlocal named, unsized
        fresh = [item for item in ids if item not in compared]
        compared.update(fresh)
        for start in range(0, len(fresh), LOOKUP_BATCH):
            found = run(["lookup", "--", *[str(item) for item in fresh[start : start + LOOKUP_BATCH]]])
            for item in found.get("items") or []:
                asset = item.get("asset")
                if not isinstance(asset, dict):
                    continue
                unsized += _has_unknown_size(asset)
                verdict = _compare(asset, size, digest, allow_network, export) or _weaker(asset, name, capture)
                if verdict is None:
                    continue
                if verdict["reason"] == "sameName":
                    named += 1
                    if named > MAX_NAME_MATCHES:
                        continue
                matches.append({**verdict, **_row(asset)})

    def exact() -> bool:
        return any(item["kind"] == "exact" for item in matches)

    complete = True
    if capture is not None:
        ids, complete = _taken_around(capture, run)
        if not complete:
            notes.append(f"Only the newest {len(ids)} assets around the capture date were compared.")
        compare(ids)
    if not exact():
        # The date in Photos can be edited, so a miss by date still looks for
        # the name.
        read, cursor = 0, "start" if _stem(name) else None
        while cursor and not exact():
            page = run(["search", "--limit", str(PAGE), "--cursor", cursor, "--", _stem(name)])
            compare(_same_name(page, name))
            read += int((page.get("coverage") or {}).get("scanned") or 0)
            cursor = page.get("nextCursor")
            if not full:
                break
        if not exact():
            if capture is None:
                complete = False
                notes.append("The file has no capture date, so only assets with the same name were compared.")
            if cursor:
                complete = False
                notes.append(
                    f"Names were checked in {read:,} assets only. To check every asset, which can take "
                    "minutes, use --full (full: true over MCP)."
                )
            if unsized:
                complete = False
                notes.append(f"Photos gave no size for files of {unsized} asset(s), so their bytes weren't checked.")
            notes.append("Hidden photos are not checked.")
    if named > MAX_NAME_MATCHES:
        notes.append(f"{named} assets share the file's name; {MAX_NAME_MATCHES} are listed.")
    if any(item["reason"] == "sameSize" for item in matches):
        notes.append("A sameSize match was not compared byte for byte; its detail says why.")
    matches.sort(key=lambda item: item["kind"] != "exact")
    return {
        "file": {
            "name": name,
            "bytes": size,
            "sha256": digest,
            "captureDate": capture.moment.isoformat(timespec="seconds") if capture else None,
        },
        "items": matches,
        "count": len(matches),
        "exact": sum(1 for item in matches if item["kind"] == "exact"),
        "compared": len(compared),
        "complete": complete,
        "notes": notes,
    }


def _taken_around(capture: Capture, run: Callable[[list[str]], Any]) -> tuple[list[int], bool]:
    """Ids of the assets taken around the capture date, and whether that is all of them."""

    margin = timedelta(minutes=5) if capture.precise else timedelta(hours=26)
    ids: list[int] = []
    cursor: str | None = "start"
    while cursor and len(ids) < MAX_CANDIDATES:
        page = run([
            "recent", "--since", _stamp(capture.moment - margin), "--until", _stamp(capture.moment + margin),
            "--limit", str(PAGE), "--cursor", cursor,
        ])
        ids += [int(row["id"]) for row in page.get("items") or []]
        cursor = page.get("nextCursor")
    return ids, cursor is None


def _same_name(page: dict[str, Any], name: str) -> list[int]:
    """Ids on a search page with the file's name, whatever the extension.
    Search also returns names that contain it, and albums with this title."""

    return [
        int(row["id"])
        for row in page.get("items") or []
        if _stem(str(row.get("originalFilename") or "")).casefold() == _stem(name).casefold()
    ]


def _stamp(moment: datetime) -> str:
    return moment.astimezone(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def _stem(name: str) -> str:
    """A file name without its extension, spaces normalized: macOS puts a
    narrow no-break space in screenshot names."""

    return " ".join(unicodedata.normalize("NFC", name.rpartition(".")[0] or name).split())


def _compare(
    asset: dict[str, Any], size: int, digest: str, allow_network: bool, export: Callable[..., dict[str, Any]]
) -> dict[str, Any] | None:
    """`exact` when one of the asset's files has these bytes, or `possible`
    when its size agrees and its bytes could not be read."""

    unread: dict[str, Any] | None = None
    for resource in asset.get("resources") or []:
        role = ROLE_FOR_TYPE.get(str(resource.get("type")))
        if role is None or resource.get("fileSize") != size:
            continue
        if shutil.disk_usage(tempfile.gettempdir()).free < size + MIN_FREE_BYTES:
            unread = _possible("sameSize", "There is not enough free space to copy the file and compare it.", role)
            continue
        try:
            with tempfile.TemporaryFile() as copy:
                written = export(
                    str(asset["id"]), role, copy.fileno(), allow_network=allow_network, timeout=HASH_TIMEOUT
                )
        except HostedBrokerError as error:
            unread = _possible("sameSize", error.message, role)
            continue
        if written.get("sha256") == digest:
            return {"kind": "exact", "reason": "sameBytes", "resource": role}
    return unread


def _has_unknown_size(asset: dict[str, Any]) -> bool:
    """Whether Photos left out the size of a file, so `_compare` skipped it."""

    return any(
        resource.get("type") in ROLE_FOR_TYPE and resource.get("fileSize") is None
        for resource in asset.get("resources") or []
    )


def _weaker(asset: dict[str, Any], name: str, capture: Capture | None) -> dict[str, Any] | None:
    unchecked = "Photos gave no size for at least one of its files, so those bytes weren't checked."
    if capture is None:
        same_name = _stem(str(asset.get("originalFilename") or "")).casefold() == _stem(name).casefold()
        detail = f"The names agree. {unchecked if _has_unknown_size(asset) else 'The bytes do not.'}"
        return _possible("sameName", detail) if same_name else None
    try:
        taken = datetime.fromisoformat(str(asset.get("creationDate")))
        apart = abs((taken - capture.moment).total_seconds())
    except (TypeError, ValueError):
        return None
    if apart > 1:
        return None
    if _has_unknown_size(asset):
        return _possible("sameCaptureDate", f"Taken in the same second. {unchecked}")
    return _possible(
        "sameCaptureDate",
        "Taken in the same second, but the bytes differ: an edited, resized, or converted copy, or a neighboring shot.",
    )


def _possible(reason: str, detail: str, role: str | None = None) -> dict[str, Any]:
    verdict = {"kind": "possible", "reason": reason, "detail": detail}
    return {**verdict, "resource": role} if role else verdict


def _row(asset: dict[str, Any]) -> dict[str, Any]:
    return {
        key: asset.get(key)
        for key in (
            "id", "localIdentifier", "cloudIdentifier", "originalFilename", "creationDate", "mediaType",
            "pixelWidth", "pixelHeight", "hasAdjustments", "favorite", "locallyAvailable", "inCloud",
        )
    }


def human_lines(payload: dict[str, Any]) -> list[str]:
    lines = [
        f"{item['kind']}\t{item['id']}\t{item.get('originalFilename') or ''}\t{item.get('creationDate') or ''}"
        f"\t{item.get('detail') or 'identical bytes'}"
        for item in payload["items"]
    ]
    if not lines:
        lines = ["No match found." if payload["complete"] else "No match found among the assets compared."]
    return [*lines, *payload["notes"]]


__all__ = ["Capture", "MatchInputError", "human_lines", "match_file", "read_capture"]
