"""`photoctl export`: the destination file is ours, the bytes are the host's.

The client creates every file itself and hands the host an open
descriptor, so these tests check the half that lives here: no file is
ever replaced, a failure leaves nothing behind, and a file only takes its
final name once the host's byte count matches what is on disk.
"""

from __future__ import annotations

import hashlib
import json
import os
import signal
import subprocess
import sys

import pytest

from fakes import FakeCapabilityHost
from photoctl import PROTOCOL_VERSION
from photoctl.broker import HostedBrokerError, request_export
from photoctl.export import (
    ExportArgumentError,
    export_asset,
    final_name,
    parse_roles,
    rename_exclusive,
    safe_filename,
)


def fake_request(files: dict[str, bytes], *, errors: dict[str, tuple[str, str]] | None = None, lie: int = 0):
    """A stand-in for the host: writes `files[role]` into the descriptor."""

    errors = errors or {}

    def request(token, role, descriptor, *, allow_network=False, timeout=600):
        if role in errors:
            code, message = errors[role]
            raise HostedBrokerError(code, message)
        data = files[role]
        os.write(descriptor, data)
        return {
            "id": 42,
            "localIdentifier": "L/L0/001",
            "role": role,
            "type": {"original": "photo", "edited": "fullSizePhoto", "live": "pairedVideo"}.get(role, "alternatePhoto"),
            "resourceFilename": {"original": "IMG_0001.HEIC", "edited": "FullSizeRender.heic", "live": "IMG_0001.MOV"}.get(role, "IMG_0001.DNG"),
            "assetFilename": "IMG_0001.HEIC",
            "uti": "public.heic",
            "bytes": len(data) + lie,
            "sha256": hashlib.sha256(data).hexdigest(),
        }

    return request


@pytest.fixture
def out(tmp_path):
    """An empty folder of the test's own; tmp_path also holds conftest's."""
    folder = tmp_path / "out"
    folder.mkdir()
    return folder


def leftovers(folder):
    return sorted(name for name in os.listdir(folder) if name.endswith(".partial"))


# --- choosing the files -----------------------------------------------------


def test_the_original_is_the_default():
    assert parse_roles(None) == (["original"], False)


def test_roles_can_repeat_or_be_comma_separated_and_keep_one_order():
    assert parse_roles(["live,original", "raw"]) == (["original", "live", "raw"], False)


def test_all_asks_for_what_exists():
    assert parse_roles(["all"]) == (["original", "edited", "live", "raw"], True)


def test_an_unknown_role_is_refused():
    with pytest.raises(ExportArgumentError, match="thumbnail"):
        parse_roles(["thumbnail"])


# --- names ------------------------------------------------------------------


def test_an_edit_is_named_after_the_asset_not_full_size_render():
    assert final_name("edited", {"resourceFilename": "FullSizeRender.heic", "assetFilename": "IMG_0001.HEIC", "id": 1}) == "IMG_0001 (edited).heic"


@pytest.mark.parametrize(
    "name", ["../../etc/passwd", "/etc/passwd", ".hidden", "a:b", ". .zshenv", " .. . .ssh", "\t.x"]
)
def test_a_name_from_photos_cannot_leave_the_folder_or_hide(name):
    cleaned = safe_filename(name)
    assert "/" not in cleaned
    assert not cleaned.startswith(".")


def test_a_name_from_photos_carries_no_control_characters_and_fits_the_volume():
    """A filename is someone else's text. Escapes would reach the terminal,
    and a name past 255 bytes fails the rename after the whole download."""
    name = final_name("original", {"resourceFilename": "\x1b[2Ja\nb\x7f" + "é" * 300 + ".HEIC", "id": 1})
    assert not any(ord(character) < 32 or 127 <= ord(character) < 160 for character in name)
    assert len(name.encode("utf-8")) <= 255
    assert name.endswith(".HEIC")


# --- writing ----------------------------------------------------------------


def test_an_export_writes_the_bytes_the_host_sent(out):
    payload = export_asset("42", out, ["original"], request=fake_request({"original": b"heic-bytes"}))
    item = payload["items"][0]
    assert item["status"] == "exported"
    assert (out / "IMG_0001.HEIC").read_bytes() == b"heic-bytes"
    assert (out / "IMG_0001.HEIC").stat().st_mode & 0o777 == 0o600
    assert item["sha256"] == hashlib.sha256(b"heic-bytes").hexdigest()
    assert item["bytes"] == 10
    assert leftovers(out) == []


def test_an_existing_file_is_never_replaced(out):
    (out / "IMG_0001.HEIC").write_bytes(b"mine")
    payload = export_asset("42", out, ["original"], request=fake_request({"original": b"theirs"}))
    assert payload["items"][0]["code"] == "destination_exists"
    assert (out / "IMG_0001.HEIC").read_bytes() == b"mine"
    assert leftovers(out) == []


def test_a_dangling_symlink_is_not_followed(out):
    target = out / "elsewhere"
    (out / "IMG_0001.HEIC").symlink_to(target)
    payload = export_asset("42", out, ["original"], request=fake_request({"original": b"x"}))
    assert payload["items"][0]["code"] == "destination_exists"
    assert not target.exists()


def test_a_size_the_host_did_not_write_fails_and_leaves_nothing(out):
    payload = export_asset("42", out, ["original"], request=fake_request({"original": b"abc"}, lie=5))
    assert payload["items"][0]["status"] == "failed"
    assert os.listdir(out) == []


def test_a_file_only_in_icloud_is_unavailable_not_an_empty_success(out):
    request = fake_request({}, errors={"original": ("cloud_only", "Pass --icloud.")})
    payload = export_asset("42", out, ["original"], request=request)
    assert payload["items"][0]["status"] == "unavailable"
    assert payload["exported"] == 0
    assert os.listdir(out) == []


def test_all_skips_what_the_asset_does_not_have(out):
    request = fake_request(
        {"original": b"o", "live": b"v"},
        errors={
            "edited": ("resource_unavailable", "no edits"),
            "raw": ("resource_unavailable", "no RAW"),
        },
    )
    payload = export_asset("42", out, ["original", "edited", "live", "raw"], optional=True, request=request)
    assert [item["status"] for item in payload["items"]] == ["exported", "skipped", "exported", "skipped"]
    assert payload["failed"] == 0
    assert sorted(os.listdir(out)) == ["IMG_0001.HEIC", "IMG_0001.MOV"]


def test_an_interrupted_export_leaves_nothing(tmp_path):
    def interrupted(token, role, descriptor, **_kwargs):
        os.write(descriptor, b"partial")
        raise KeyboardInterrupt

    folder = tmp_path / "new"
    with pytest.raises(KeyboardInterrupt):
        export_asset("42", folder, ["original"], request=interrupted)
    assert not folder.exists()


@pytest.mark.parametrize("name, code", [("SIGINT", -signal.SIGINT), ("SIGHUP", 129), ("SIGTERM", 143)])
def test_ctrl_c_or_a_closed_window_ends_an_export_quietly_and_leaves_nothing(tmp_path, repo_root, name, code):
    """Ctrl-C printed a traceback, and closing the window left the .partial file."""

    script = f"""
import functools, os, signal, time
import photoctl.export as export
from photoctl.cli import main
def interrupted(token, role, descriptor, **_):
    os.write(descriptor, b"partial")
    os.kill(os.getpid(), signal.{name})
    time.sleep(30)
export.export_asset = functools.partial(export.export_asset, request=interrupted)
signal.signal(signal.SIGINT, signal.default_int_handler)  # a background shell ignores Ctrl-C
raise SystemExit(main(["export", "42", "--out", {str(tmp_path / "new")!r}]))
"""
    done = subprocess.run([sys.executable, "-c", script], cwd=repo_root, capture_output=True, text=True, timeout=60)
    assert (done.returncode, done.stdout, done.stderr) == (code, "", "")
    assert not (tmp_path / "new").exists()


def test_a_file_as_the_destination_is_refused(tmp_path):
    target = tmp_path / "file"
    target.write_bytes(b"")
    with pytest.raises(ExportArgumentError, match="folder"):
        export_asset("42", target, ["original"], request=fake_request({}))


def test_a_destination_this_account_cannot_open_is_refused_plainly(tmp_path):
    closed = tmp_path / "closed"
    closed.mkdir()
    closed.chmod(0)
    try:
        with pytest.raises(ExportArgumentError, match="Permission denied"):
            export_asset("42", closed / "out", ["original"], request=fake_request({}))
    finally:
        closed.chmod(0o700)


def test_a_name_the_volume_refuses_fails_that_file_and_goes_on(out, monkeypatch):
    """Too long for the volume, or a volume gone: a failed item, not a crash."""
    import photoctl.export as export_module

    def refuse(source, target):
        raise OSError(63, "File name too long", str(target))

    monkeypatch.setattr(export_module, "rename_exclusive", refuse)
    request = fake_request({"original": b"o", "live": b"v"})
    payload = export_asset("42", out, ["original", "live"], request=request)
    assert [item["status"] for item in payload["items"]] == ["failed", "failed"]
    assert payload["items"][0]["code"] == "export_failed"
    assert os.listdir(out) == []


def test_a_volume_without_exclusive_rename_or_links_still_refuses_to_replace(out, monkeypatch):
    """exFAT: no RENAME_EXCL and no hard links."""
    import errno as errno_module

    import photoctl.export as export_module

    monkeypatch.setattr(export_module._libc, "renamex_np", None, raising=False)

    def no_links(source, target):
        raise OSError(errno_module.ENOTSUP, "Operation not supported")

    monkeypatch.setattr(export_module.os, "link", no_links)
    (out / "IMG_0001.MOV").write_bytes(b"mine")
    request = fake_request({"original": b"o", "live": b"v"})
    payload = export_asset("42", out, ["original", "live"], request=request)
    assert [item["status"] for item in payload["items"]] == ["exported", "failed"]
    assert (out / "IMG_0001.HEIC").read_bytes() == b"o"
    assert (out / "IMG_0001.MOV").read_bytes() == b"mine"
    assert leftovers(out) == []


def test_every_folder_the_export_made_is_removed_when_nothing_was_written(tmp_path):
    request = fake_request({}, errors={"original": ("not_found", "Asset 9 was not found.")})
    export_asset("9", tmp_path / "x" / "a" / "b", ["original"], request=request)
    assert not (tmp_path / "x").exists()


def test_rename_exclusive_refuses_an_existing_name(tmp_path):
    source = tmp_path / "a"
    source.write_bytes(b"a")
    target = tmp_path / "b"
    target.write_bytes(b"b")
    with pytest.raises(FileExistsError):
        rename_exclusive(source, target)
    assert target.read_bytes() == b"b"


# --- the descriptor really crosses the socket -----------------------------------


def test_request_export_sends_the_open_file_to_the_host(tmp_path, monkeypatch):
    def host(request):
        assert request["operation"] == "export"
        assert set(request) - {"_descriptors"} == {
            "protocolVersion",
            "operation",
            "asset",
            "resource",
            "allowNetwork",
            "deadlineEpoch",
        }
        (descriptor,) = request["_descriptors"]
        os.write(descriptor, b"from the host")
        return {"status": "ok", "protocolVersion": PROTOCOL_VERSION, "bytes": 13}

    path = tmp_path / "out"
    with FakeCapabilityHost(host) as fake:
        fake.install(monkeypatch)
        descriptor = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        try:
            response = request_export("42", "original", descriptor)
        finally:
            os.close(descriptor)
    assert response["bytes"] == 13
    assert path.read_bytes() == b"from the host"


def test_the_cli_reports_every_file_and_fails_on_the_first_that_was_not_written(tmp_path, monkeypatch, capsys):
    import photoctl.export as export_module
    from photoctl.cli import main

    request = fake_request({"original": b"o"}, errors={"live": ("resource_unavailable", "not a Live Photo")})
    real_export = export_module.export_asset
    monkeypatch.setattr(
        export_module,
        "export_asset",
        lambda *args, **kwargs: real_export(*args, **{**kwargs, "request": request}),
    )
    code = main(["export", "42", "--out", str(tmp_path), "--resource", "original,live", "--json"])
    captured = capsys.readouterr()
    payload = json.loads(captured.out)
    assert code == 1
    assert [item["status"] for item in payload["items"]] == ["exported", "unavailable"]
    assert json.loads(captured.err)["code"] == "resource_unavailable"


def test_the_cli_refuses_a_timeout_out_of_range(tmp_path, capsys):
    from photoctl.cli import main

    assert main(["export", "42", "--out", str(tmp_path), "--timeout", "5", "--json"]) == 2
    assert json.loads(capsys.readouterr().err)["code"] == "invalid_argument"
