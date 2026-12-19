from __future__ import annotations

import pytest

from photoctl.broker import HostUnavailable, _request


def test_connection_refused_is_unavailable_even_if_socket_exists(monkeypatch, tmp_path):
    sock = tmp_path / "capability-host.sock"
    sock.write_bytes(b"")

    class FakeSocket:
        def settimeout(self, _timeout):
            return None

        def connect(self, _path):
            raise ConnectionRefusedError("Connection refused")

        def close(self):
            return None

    monkeypatch.setattr(
        "photoctl.broker.socket_metadata",
        lambda: {"secure": True, "exists": True, "path": str(sock), "error": None},
    )
    monkeypatch.setattr("photoctl.broker.socket_path", lambda: sock)
    monkeypatch.setattr("photoctl.broker.socket.socket", lambda *args, **kwargs: FakeSocket())

    with pytest.raises(HostUnavailable):
        _request({"protocolVersion": 1, "operation": "ping"}, timeout=1)


@pytest.mark.parametrize("entrypoint", ["run", "run_hosted"])
@pytest.mark.parametrize("literal", ["42", "--json", "--format=json"])
def test_json_mode_preserves_arguments_after_separator(monkeypatch, entrypoint, literal):
    from fakes import FakeCapabilityHost, ok_run
    from photoctl import broker

    with FakeCapabilityHost(lambda request: ok_run('{"asset": {"id": 42}}')) as fake:
        fake.install(monkeypatch)
        argv = ["show", "--", literal]
        if entrypoint == "run":
            assert broker.run(argv, json_mode=True) == 0
        else:
            assert broker.run_hosted(argv)["asset"]["id"] == 42
        sent = fake.requests[-1]["argv"]
    separator = sent.index("--")
    assert "--json" in sent[:separator]
    assert sent[separator + 1:] == [literal]


def test_an_attached_image_mode_is_read_and_a_bad_one_says_why(monkeypatch, capsys):
    """`--image-mode=MODE` was ignored, and an unknown mode drew nothing
    and said nothing."""

    import base64

    from photoctl import broker

    monkeypatch.setenv("PHOTOCTL_IMAGES_FORCE", "1")
    response = {"previewBase64": base64.b64encode(b"\xff\xd8\xffbytes").decode()}
    broker._maybe_draw_preview(response, json_mode=False, argv=["show", "--images", "--image-mode=bogus", "--", "42"])
    captured = capsys.readouterr()
    assert captured.out == ""
    assert captured.err.startswith("No preview: Unknown image mode 'bogus'")
    assert captured.err.count("\n") == 1
