"""`photoctl match`: the date inside a file, and what counts as a match."""

from __future__ import annotations

import hashlib
import io
import json
import os
import struct
from datetime import datetime, timezone

import pytest

from fakes import FakeCapabilityHost, ok_run
from photoctl import PROTOCOL_VERSION
from photoctl.cli import main
from photoctl.match import read_capture


def tiff(taken: bytes = b"2026:05:01 10:20:30\x00", zone: bytes | None = b"+02:00\x00") -> bytes:
    """A TIFF block with DateTimeOriginal and, optionally, its zone."""

    entries = [(0x9003, taken)] + ([(0x9011, zone)] if zone else [])
    exif_at = 8 + 2 + 12 + 4
    data_at = exif_at + 2 + 12 * len(entries) + 4
    directory, data = struct.pack(">H", len(entries)), b""
    for tag, value in entries:
        directory += struct.pack(">HHII", tag, 2, len(value), data_at + len(data))
        data += value
    first = struct.pack(">HHHII", 1, 0x8769, 4, 1, exif_at) + b"\x00" * 4
    return b"MM\x00*" + struct.pack(">I", 8) + first + directory + b"\x00" * 4 + data


def jpeg(**kwargs) -> bytes:
    return b"\xff\xd8\xff\xe1\x00\x00Exif\x00\x00" + tiff(**kwargs) + b"pixels"


def movie(body: bytes) -> bytes:
    moov = struct.pack(">I", 8 + len(body)) + b"moov" + body
    return struct.pack(">I", 16) + b"ftypqt  \x00\x00\x00\x00" + struct.pack(">I", 12) + b"mdat1234" + moov


def capture_of(data: bytes):
    return read_capture(io.BytesIO(data), len(data))


TAKEN = datetime(2026, 5, 1, 8, 20, 30, tzinfo=timezone.utc)


def test_the_capture_date_is_read_from_each_kind_of_file():
    assert (capture_of(jpeg()).moment, capture_of(jpeg()).precise) == (TAKEN, True)
    assert capture_of(tiff()).moment == TAKEN
    assert capture_of(b"\x89PNG\r\n\x1a\n" + b"\x00" * 8 + b"eXIf" + tiff()).moment == TAKEN
    assert capture_of(movie(b"keys2026-05-01T10:20:30+0200")).moment == TAKEN
    seconds = int((TAKEN - datetime(1904, 1, 1, tzinfo=timezone.utc)).total_seconds())
    header = capture_of(movie(b"\x00\x00\x00\x6cmvhd" + struct.pack(">III", 0, seconds, 0)))
    assert (header.moment, header.precise) == (TAKEN, False)
    assert capture_of(jpeg(zone=None)).precise is False


@pytest.mark.parametrize(
    "data",
    [b"x", b"MM\x00*\xff\xff\xff\xff", jpeg()[:40], jpeg(taken=b"not a date at all!!\x00"), jpeg(taken=b"0001:01:01 00:00:00\x00"),
     jpeg(taken=b"9999:12:31 23:59:59\x00"), movie(b"mvhd"), b"\x00" * 64],
)
def test_a_file_with_no_readable_date_has_none(data):
    assert capture_of(data) is None


class Library:
    """A fake host with one dated asset whose file holds `content`."""

    def __init__(self, content: bytes, *, name: str = "IMG_1.JPG", taken: str = "2026-05-01T08:20:30Z"):
        self.content = content
        self.asset = {
            "id": 7, "originalFilename": name, "creationDate": taken,
            "resources": [{"type": "photo", "fileSize": len(content)}],
        }
        self.commands: list[list[str]] = []

    def __call__(self, request):
        if request["operation"] == "export":
            os.write(request["_descriptors"][0], self.content)
            return {
                "status": "ok", "protocolVersion": PROTOCOL_VERSION, "bytes": len(self.content),
                "sha256": hashlib.sha256(self.content).hexdigest(), "resource": request.get("resource", "original"),
                "filename": self.asset["originalFilename"],
            }
        argv = request["argv"]
        self.commands.append(argv)
        if argv[0] == "recent":
            return ok_run(json.dumps({"items": [{"id": 7}], "count": 1, "nextCursor": None}))
        if argv[0] == "search":
            # The asset is past the newest 2,000, as in any library with some history.
            first = "start" in argv
            return ok_run(json.dumps({
                "items": [] if first else [{"id": 7, "originalFilename": self.asset["originalFilename"]}],
                "nextCursor": "page2" if first else None, "coverage": {"scanned": 2000 if first else 500},
            }))
        return ok_run(json.dumps({"items": [{"asset": self.asset}]}))


def run_match(library, path, monkeypatch, capsys, *flags):
    with FakeCapabilityHost(library) as host:
        host.install(monkeypatch)
        code = main(["match", str(path), "--json", *flags])
    out = capsys.readouterr()
    return code, json.loads(out.out or out.err)


def test_identical_bytes_are_an_exact_match_found_by_date(tmp_path, monkeypatch, capsys):
    photo = tmp_path / "renamed.jpg"
    photo.write_bytes(jpeg())
    library = Library(jpeg())
    code, payload = run_match(library, photo, monkeypatch, capsys)
    assert code == 0
    assert (payload["exact"], payload["complete"]) == (1, True)
    assert payload["items"][0]["reason"] == "sameBytes"
    assert payload["file"]["sha256"] == hashlib.sha256(jpeg()).hexdigest()
    assert [argv[0] for argv in library.commands] == ["recent", "lookup"], "an exact match needs no name search"


def test_a_converted_copy_is_possible_never_exact(tmp_path, monkeypatch, capsys):
    photo = tmp_path / "IMG_1.jpg"
    photo.write_bytes(jpeg() + b"recompressed")
    code, payload = run_match(Library(jpeg()), photo, monkeypatch, capsys)
    assert code == 0
    assert payload["exact"] == 0
    assert [(item["kind"], item["reason"]) for item in payload["items"]] == [("possible", "sameCaptureDate")]


def test_same_size_with_other_bytes_is_not_exact(tmp_path, monkeypatch, capsys):
    photo = tmp_path / "other.jpg"
    photo.write_bytes(b"A" * 40)
    _, payload = run_match(Library(b"B" * 40), photo, monkeypatch, capsys)
    assert payload["exact"] == 0


@pytest.mark.parametrize("content, reason", [(jpeg(), "sameCaptureDate"), (b"no metadata", "sameName")])
def test_a_file_photos_gives_no_size_for_was_not_compared(tmp_path, monkeypatch, capsys, content, reason):
    """Identical files were reported as different, and the check as complete."""

    photo = tmp_path / "IMG_1.JPG"
    photo.write_bytes(content)
    library = Library(content)
    library.asset["resources"][0]["fileSize"] = None
    _, payload = run_match(library, photo, monkeypatch, capsys, "--full")
    assert [item["reason"] for item in payload["items"]] == [reason]
    assert "weren't checked" in payload["items"][0]["detail"]
    assert payload["complete"] is False
    assert "no size" in " ".join(payload["notes"])


def test_an_old_undated_copy_is_found_with_full_and_never_called_missing_without(tmp_path, monkeypatch, capsys):
    photo = tmp_path / "IMG_1.JPG"
    photo.write_bytes(b"no metadata")
    _, payload = run_match(Library(b"no metadata"), photo, monkeypatch, capsys)
    assert (payload["count"], payload["complete"]) == (0, False)
    assert "checked in 2,000 assets only" in " ".join(payload["notes"])
    _, payload = run_match(Library(b"no metadata"), photo, monkeypatch, capsys, "--full")
    assert payload["exact"] == 1


def test_a_dated_file_is_not_called_missing_when_names_were_only_partly_checked(tmp_path, monkeypatch, capsys):
    """Its date may have been changed in Photos."""

    photo = tmp_path / "IMG_9.jpg"
    photo.write_bytes(jpeg(taken=b"2020:01:01 00:00:00\x00"))
    _, payload = run_match(Library(jpeg()), photo, monkeypatch, capsys)
    assert (payload["exact"], payload["complete"]) == (0, False)
    _, payload = run_match(Library(jpeg()), photo, monkeypatch, capsys, "--full")
    assert (payload["exact"], payload["complete"]) == (0, True)


def test_a_relative_name_may_start_with_a_tilde(tmp_path, monkeypatch, capsys):
    (tmp_path / "~image.jpg").write_bytes(jpeg())
    monkeypatch.chdir(tmp_path)
    code, payload = run_match(Library(jpeg()), "~image.jpg", monkeypatch, capsys)
    assert (code, payload["exact"]) == (0, 1)


@pytest.mark.parametrize("make", [lambda p: None, lambda p: p.mkdir(), lambda p: p.touch(), lambda p: os.mkfifo(p)])
def test_a_path_that_is_not_a_readable_file_is_refused(make, tmp_path, monkeypatch, capsys):
    target = tmp_path / "thing.jpg"
    make(target)
    code, payload = run_match(Library(b""), target, monkeypatch, capsys)
    assert (code, payload["code"]) == (2, "invalid_argument")
