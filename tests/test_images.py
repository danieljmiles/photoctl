from __future__ import annotations

import base64
import io
from typing import Any
from unittest.mock import patch

import pytest
from PIL import Image

from photoctl import images
from photoctl.images import (
    IMAGE_MAX_HEIGHT_CELLS,
    ImageError,
    ImageMode,
    detect_image_mode,
    maybe_render_preview,
    render_artwork,
    render_artwork_or_none,
    render_halfblock,
    render_iterm2,
    render_kitty,
    render_preview,
    should_render_images,
)


def image_bytes(width: int = 20, height: int = 20, *, fmt: str = "JPEG") -> bytes:
    image = Image.new("RGB", (width, height), color=(200, 50, 25))
    output = io.BytesIO()
    image.save(output, format=fmt)
    return output.getvalue()


def test_detect_image_mode_override_wins() -> None:
    assert (
        detect_image_mode(environ={"PHOTOCTL_IMAGE_MODE": "halfblock", "TERM_PROGRAM": "ghostty"})
        == "halfblock"
    )
    assert detect_image_mode(environ={"PHOTOCTL_IMAGE_MODE": "none", "TERM_PROGRAM": "kitty"}) == "none"


def test_detect_image_mode_priority_and_none() -> None:
    assert (
        detect_image_mode(environ={"TERM_PROGRAM": "ghostty", "COLORTERM": "truecolor"}) == "kitty"
    )
    assert (
        detect_image_mode(environ={"TERM_PROGRAM": "iTerm.app", "COLORTERM": "truecolor"}) == "iterm2"
    )
    assert detect_image_mode(environ={"COLORTERM": "24bit"}) == "halfblock"
    assert detect_image_mode(environ={"TERM": "xterm-256color"}) == "none"
    assert detect_image_mode(environ={}) == "none"


def test_detects_blink_kitty_and_truecolor_term_variants() -> None:
    assert detect_image_mode(environ={"LC_TERMINAL": "Blink"}) == "iterm2"
    assert detect_image_mode(environ={"LC_TERMINAL": "iterm2"}) == "iterm2"
    assert detect_image_mode(environ={"KITTY_WINDOW_ID": "1"}) == "kitty"
    assert detect_image_mode(environ={"KONSOLE_VERSION": "240500"}) == "kitty"
    assert detect_image_mode(environ={"TERM_PROGRAM": "wezterm"}) == "kitty"
    assert detect_image_mode(environ={"TERM": "xterm-direct"}) == "halfblock"
    assert detect_image_mode(environ={"TERM": "xterm-truecolor"}) == "halfblock"


def test_no_color_suppresses_halfblock_unless_forced() -> None:
    assert detect_image_mode(environ={"COLORTERM": "truecolor", "NO_COLOR": "1"}) == "none"
    assert (
        detect_image_mode(
            environ={"PHOTOCTL_IMAGE_MODE": "halfblock", "NO_COLOR": "1", "COLORTERM": "truecolor"}
        )
        == "halfblock"
    )


@pytest.mark.parametrize(
    ("json_output", "tty", "images_enabled", "expected"),
    [
        (True, True, True, False),
        (False, False, True, False),
        (False, True, False, False),
        (False, True, True, True),
    ],
)
def test_should_render_images(
    json_output: bool, tty: bool, images_enabled: bool, expected: bool
) -> None:
    assert (
        should_render_images(
            json_output=json_output,
            output_is_tty=tty,
            images=images_enabled,
            environ={"TERM": "xterm-256color"},
        )
        is expected
    )


def test_should_render_images_needs_the_flag_and_a_capable_terminal() -> None:
    assert should_render_images(output_is_tty=True, environ={"TERM": "xterm"}) is False
    assert (
        should_render_images(
            json_output=False,
            output_is_tty=True,
            images=True,
            environ={"TERM": "dumb"},
        )
        is False
    )
    assert (
        should_render_images(
            json_output=False,
            output_is_tty=False,
            environ={"PHOTOCTL_IMAGES_FORCE": "1", "TERM": "dumb"},
        )
        is True
    )


def test_json_path_never_calls_render() -> None:
    with patch.object(images, "render_artwork_or_none") as render:
        assert (
            maybe_render_preview(
                image_bytes(),
                json_output=True,
                images=True,
                output_is_tty=True,
                environ={"PHOTOCTL_IMAGES_FORCE": "1", "TERM_PROGRAM": "ghostty"},
            )
            is None
        )
        render.assert_not_called()


def test_render_kitty_is_chunked_png_with_quiet_flag() -> None:
    output = render_kitty(image_bytes(100, 100), width=12)
    assert output.startswith("\x1b_Ga=T,f=100,t=d,c=12,q=2,")
    assert "q=2" in output
    chunks = []
    for part in output.split("\x1b\\"):
        if ";" in part:
            chunks.append(part.partition(";")[2])
    decoded = base64.b64decode("".join(chunks))
    assert decoded.startswith(b"\x89PNG\r\n\x1a\n")
    assert all(len(chunk) <= 4096 for chunk in chunks)


def test_render_iterm2_contains_bounded_width_and_png_size() -> None:
    output = render_iterm2(image_bytes(), width=18)
    assert output.startswith("\x1b]1337;File=inline=1;")
    assert "width=18" in output
    assert "size=" in output
    assert "preserveAspectRatio=1" in output
    assert output.endswith("\a")
    payload = output.partition(":")[2][:-1]
    assert base64.b64decode(payload).startswith(b"\x89PNG")


def test_render_halfblock_has_expected_geometry_and_reset() -> None:
    output = render_halfblock(image_bytes(20, 20), width=10)
    lines = output.splitlines()
    assert len(lines) == 5
    assert all(line.count("▀") == 10 for line in lines)
    assert all(line.endswith("\x1b[0m") for line in lines)
    assert "\x1b[38;2;200;50;25m" in output
    assert "\x1b[48;2;200;50;25m" in output


def test_render_halfblock_caps_extreme_output_height() -> None:
    output = render_halfblock(image_bytes(1, 100), width=80)
    assert len(output.splitlines()) == IMAGE_MAX_HEIGHT_CELLS


@pytest.mark.parametrize("width", [0, 81, True, 3.5])
def test_renderers_reject_unsafe_width(width: Any) -> None:
    with pytest.raises(ImageError, match="width"):
        render_halfblock(image_bytes(), width=width)


def test_render_rejects_bad_image_and_pixel_or_dimension_bombs(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    with pytest.raises(ImageError, match="could not be decoded"):
        render_artwork(b"not an image", mode="halfblock")

    monkeypatch.setattr(images, "IMAGE_MAX_PIXELS", 8)
    with pytest.raises(ImageError, match="pixel limit"):
        render_artwork(image_bytes(3, 3), mode="halfblock")

    monkeypatch.setattr(images, "IMAGE_MAX_PIXELS", 40_000_000)
    monkeypatch.setattr(images, "IMAGE_MAX_DIMENSION", 2)
    with pytest.raises(ImageError, match="2-pixel limit"):
        render_artwork(image_bytes(3, 1), mode="halfblock")


def test_preview_rejects_oversize_payload(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(images, "IMAGE_MAX_BYTES", 4)
    with pytest.raises(ImageError, match="MiB limit"):
        render_preview(b"12345", 8, mode="halfblock")


def test_render_artwork_auto_and_explicit_none() -> None:
    body = image_bytes()
    assert "\x1b_G" in render_artwork(body, width=10, environ={"TERM_PROGRAM": "wezterm"})
    assert "q=2" in render_artwork(body, width=10, environ={"TERM_PROGRAM": "kitty"})
    assert "1337;File" in render_artwork(body, width=10, environ={"TERM_PROGRAM": "iTerm.app"})
    assert "▀" in render_artwork(body, width=10, environ={"COLORTERM": "truecolor"})
    assert render_artwork(body, environ={}) == ""
    assert render_artwork(body, mode=ImageMode.NONE) == ""


def test_render_preview_uses_env_width(monkeypatch: pytest.MonkeyPatch) -> None:
    output = render_preview(
        image_bytes(),
        environ={"PHOTOCTL_IMAGE_WIDTH": "14", "PHOTOCTL_IMAGE_MODE": "iterm2"},
    )
    assert "width=14" in output


def test_sixel_is_not_a_mode() -> None:
    with pytest.raises(ImageError, match="Unknown image mode"):
        render_artwork(image_bytes(), mode="sixel")
    assert "sixel" not in images.IMAGE_MODES


def test_render_artwork_or_none_reports_graceful_error() -> None:
    messages: list[str] = []
    assert render_artwork_or_none(b"bad", mode="halfblock", on_error=messages.append) is None
    assert len(messages) == 1
    assert "could not be decoded" in messages[0]


def test_halfblock_falls_back_to_sips_when_pillow_missing() -> None:
    with patch.object(images, "_rgb_via_pillow", side_effect=ImportError("Pillow not installed")):
        output = render_halfblock(image_bytes(), width=4)
    assert "\x1b[38;2;" in output
    assert "▀" in output
