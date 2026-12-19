"""The splash is the first thing a person sees. It has a strict contract.

Every assertion here is about something a reader would notice: the mark
keeps its shape, the panel never overruns the terminal, colour disappears
when the stream cannot host it, and no caller-supplied string can smuggle
escape codes onto the screen.
"""

from __future__ import annotations

import json
import re

import pytest

from photoctl import VERSION
from photoctl.splash import (
    BLOOM,
    BLOOM_KEYS,
    COMMANDS,
    COMPACT_BLOOM,
    COMPACT_BLOOM_KEYS,
    COMPACT_SPLASH_MIN_WIDTH,
    FULL_SPLASH_MIN_WIDTH,
    HUB,
    KEY_COLORS,
    MAX_PANEL_WIDTH,
    MUTED,
    PETALS,
    TAGLINE,
    WORDMARK,
    WORDMARK_KEYS,
    color_enabled,
    render_splash,
    render_splash_json,
    splash_width,
)
from photoctl.splash import _LETTER_KEYS

ANSI = re.compile(r"\x1b\[[0-?]*[ -/]*[@-~]")
BLOCKS = set("█▀▄▌▐")
WHEEL = ("O", "Y", "G", "E", "B", "V", "P", "R")


class TTY:
    encoding = "utf-8"

    def isatty(self) -> bool:
        return True


class Pipe:
    encoding = "utf-8"

    def isatty(self) -> bool:
        return False


class Rude:
    """A stream whose isatty() raises, as a closed pipe can."""

    encoding = "utf-8"

    def isatty(self) -> bool:
        raise OSError("stream is closed")


def plain(value: str) -> str:
    return ANSI.sub("", value)


def visible_width(value: str) -> int:
    """Terminal cells a rendered line takes, colour codes aside."""
    return len(plain(value))


def widths(rendered: str) -> set[int]:
    return {visible_width(line) for line in rendered.splitlines()}


# --- the mark -------------------------------------------------------------


def test_bloom_is_nine_rows_of_equal_width():
    assert len(BLOOM) == 9
    assert len({len(row) for row in BLOOM}) == 1


def test_bloom_is_drawn_only_from_block_elements():
    art = "".join(BLOOM)
    assert BLOCKS & set(art)
    assert set(art) <= BLOCKS | {" "}


def test_bloom_has_no_thin_box_rules():
    """Box-drawing rules change weight between terminal fonts."""
    art = "".join(BLOOM)
    for glyph in "┏┓┗┛━┃╭╮╰╯─│╂┤┬":
        assert glyph not in art


def test_bloom_is_drawn_and_never_a_pasted_emoji():
    """The Photos flower is redrawn in block cells, not borrowed as a glyph.

    An emoji is a font's own artwork: it cannot be recoloured, it changes
    between platforms, and it takes an unknown number of cells.
    """
    art = "\n".join(BLOOM)
    for glyph in ("🌸", "📷", "🖼", "🍎", "🌈"):
        assert glyph not in art


def test_bloom_is_vertically_symmetric():
    """Flipping the bloom top to bottom gives the same bloom back."""
    swap = {"▀": "▄", "▄": "▀"}
    flipped = tuple("".join(swap.get(ch, ch) for ch in row) for row in reversed(BLOOM))
    assert flipped == BLOOM


def test_bloom_is_horizontally_symmetric():
    mirror = {"▌": "▐", "▐": "▌"}
    for row in BLOOM:
        flipped = "".join(mirror.get(ch, ch) for ch in reversed(row))
        assert flipped == row


def test_compact_bloom_is_two_rows_and_narrower_than_the_full_mark():
    assert len(COMPACT_BLOOM) == 2
    assert len({len(row) for row in COMPACT_BLOOM}) == 1
    assert len(COMPACT_BLOOM[0]) < len(BLOOM[0])


# --- the colour-key grid --------------------------------------------------


@pytest.mark.parametrize(
    ("art", "keys"),
    [(BLOOM, BLOOM_KEYS), (COMPACT_BLOOM, COMPACT_BLOOM_KEYS)],
)
def test_every_lit_cell_has_a_hue_and_every_blank_cell_has_none(art, keys):
    """The glyph carries the silhouette, the key carries the hue.

    They are two parallel grids, so a cell that is lit in one and blank in
    the other would paint a colour onto nothing, or leave a block grey.
    """
    assert [len(r) for r in keys] == [len(r) for r in art]
    for row, (glyphs, hues) in enumerate(zip(art, keys)):
        for column, (glyph, key) in enumerate(zip(glyphs, hues)):
            assert (glyph == " ") == (key == " "), (row, column)


@pytest.mark.parametrize("keys", [BLOOM_KEYS, COMPACT_BLOOM_KEYS])
def test_every_key_names_a_real_colour(keys):
    for key in set("".join(keys)) - {" "}:
        assert key in KEY_COLORS


def test_the_bloom_carries_all_eight_photos_petals():
    lit = {key for key in "".join(BLOOM_KEYS) if key.isupper()}
    assert lit == set(WHEEL)


def test_the_compact_bloom_keeps_the_eight_petals_in_wheel_order():
    lit = [key for row in COMPACT_BLOOM_KEYS for key in row if key != " "]
    assert lit == ["R", "O", "Y", "G", "P", "V", "B", "E"]
    assert set(lit) == set(WHEEL)


def test_the_hub_sits_at_the_centre_of_the_bloom():
    middle = BLOOM_KEYS[len(BLOOM_KEYS) // 2]
    assert "w" in middle
    assert "w" not in "".join(BLOOM_KEYS[:4] + BLOOM_KEYS[5:])


def test_a_pale_cell_is_its_own_hue_lifted_toward_the_hub():
    for key, color in KEY_COLORS.items():
        if key == "w" or not key.islower():
            continue
        full = KEY_COLORS[key.upper()]
        assert color != full
        assert all(pale >= solid for pale, solid in zip(color, full))
        assert all(pale <= 255 for pale in color)


# --- the wordmark ---------------------------------------------------------


def test_wordmark_is_three_aligned_original_lines():
    assert len(WORDMARK) == 3
    assert len({len(line) for line in WORDMARK}) == 1
    joined = "\n".join(WORDMARK)
    assert "PHOTOCTL" not in joined
    assert "╔" not in joined


def test_every_letter_shares_a_baseline():
    """The last row is half height for all eight letters.

    A full block there sits half a cell lower than a half block, which is
    what made P, H and T hang below O, C and L.
    """
    assert "█" not in WORDMARK[2]
    assert "▀" in WORDMARK[2]


def test_wordmark_top_row_carries_full_height_stems():
    assert "█" in WORDMARK[0]


def test_the_wordmark_and_the_bloom_share_one_wheel_order():
    """PHOTOCTL is eight letters and the bloom has eight petals."""
    assert len(_LETTER_KEYS) == len("PHOTOCTL") == 8
    assert tuple(_LETTER_KEYS) == WHEEL


def test_wordmark_keys_line_up_with_the_wordmark_cell_for_cell():
    assert [len(r) for r in WORDMARK_KEYS] == [len(r) for r in WORDMARK]
    for glyphs, hues in zip(WORDMARK, WORDMARK_KEYS):
        for glyph, key in zip(glyphs, hues):
            assert key in KEY_COLORS or key == " "
            if glyph != " ":
                assert key != " "


def test_each_letter_gets_exactly_one_hue():
    """No letter is split across two petals, and no hue is used twice."""
    for hues in WORDMARK_KEYS:
        runs = [key for key in re.findall(r"(\S)\1*", hues)]
        assert runs == list(WHEEL)


# --- panel geometry -------------------------------------------------------


@pytest.mark.parametrize("width", [46, 50, 60, 67, 68, 72, 80, 100, 200])
def test_panel_never_exceeds_the_terminal_or_the_hard_cap(width):
    rendered = render_splash(color=False, width=width, version=VERSION)
    largest = max(widths(rendered))
    assert largest <= min(width, MAX_PANEL_WIDTH)


@pytest.mark.parametrize("width", [46, 60, 68, 80, 120])
def test_panel_rows_are_all_the_same_width(width):
    rendered = render_splash(color=False, width=width, version=VERSION)
    panel = [line for line in rendered.splitlines() if line.startswith(("╭", "│", "╰"))]
    assert len({visible_width(line) for line in panel}) == 1


def test_full_layout_starts_at_sixty_eight_columns():
    assert FULL_SPLASH_MIN_WIDTH == 68
    full = render_splash(color=False, width=68, version=VERSION)
    just_under = render_splash(color=False, width=67, version=VERSION)
    assert all(row in full for row in BLOOM)
    assert BLOOM[0] not in just_under
    assert COMPACT_BLOOM[0] in just_under


def test_compact_layout_floor_falls_back_to_the_text_identity():
    assert COMPACT_SPLASH_MIN_WIDTH == 46
    compact = render_splash(color=False, width=46, version=VERSION)
    tiny = render_splash(color=False, width=45, version=VERSION)
    assert COMPACT_BLOOM[0] in compact
    assert tiny == f"PhotoCTL v{VERSION}"


@pytest.mark.parametrize("width", [1, 2, 8, 15, 30, 45])
def test_narrow_terminals_get_one_clipped_line(width):
    rendered = render_splash(color=False, width=width, version=VERSION)
    assert "\n" not in rendered
    assert visible_width(rendered) <= width


def test_hard_cap_is_eighty_columns():
    assert MAX_PANEL_WIDTH == 80
    rendered = render_splash(color=False, width=400, version=VERSION)
    assert max(widths(rendered)) == 80


def test_tagline_appears_exactly_once_at_every_full_width():
    for width in (68, 80, 120):
        rendered = render_splash(color=False, width=width, version=VERSION)
        assert rendered.count(TAGLINE) == 1


def test_the_tagline_sits_below_the_bloom_rather_than_beside_it():
    """It is 43 columns wide and the mark leaves 43 beside it at the floor.

    Keeping it on its own line is what lets it wrap and centre on the panel
    instead of being pinned to the wordmark column with no slack.
    """
    rendered = render_splash(color=False, width=FULL_SPLASH_MIN_WIDTH, version=VERSION)
    line = next(row for row in rendered.splitlines() if TAGLINE in row)
    assert not any(block in line for block in BLOCKS)


def test_every_advertised_command_is_listed():
    rendered = render_splash(color=False, width=80, version=VERSION)
    for name, summary in COMMANDS:
        assert name in rendered
        assert summary in rendered


# --- colour ---------------------------------------------------------------


@pytest.mark.parametrize("width", [20, 46, 68, 80, 120])
def test_no_escape_bytes_when_colour_is_off(width):
    rendered = render_splash(color=False, width=width, version=VERSION)
    assert "\x1b" not in rendered
    assert "\x9b" not in rendered


def test_colour_uses_every_photos_petal_hue():
    rendered = render_splash(color=True, width=80, version=VERSION)
    for red, green, blue in PETALS:
        assert f"38;2;{red};{green};{blue}" in rendered
    assert f"38;2;{HUB[0]};{HUB[1]};{HUB[2]}" in rendered
    assert f"38;2;{MUTED[0]};{MUTED[1]};{MUTED[2]}" in rendered


def test_colour_is_per_cell_and_not_per_row():
    """One bloom row carries several hues, so a row is never one flat colour."""
    rendered = render_splash(color=True, width=80, version=VERSION)
    widest = next(line for line in rendered.splitlines() if BLOOM[4] in plain(line))
    assert len(set(re.findall(r"38;2;\d+;\d+;\d+", widest))) >= 5


def test_colour_changes_nothing_a_reader_would_see():
    """Stripping the escapes must give back the uncoloured render."""
    for width in (46, 68, 80):
        coloured = render_splash(color=True, width=width, version=VERSION)
        plainly = render_splash(color=False, width=width, version=VERSION)
        assert plain(coloured) == plainly


def test_every_colour_run_is_closed():
    rendered = render_splash(color=True, width=80, version=VERSION)
    assert rendered.count("\x1b[0m") == len(ANSI.findall(rendered)) // 2


def test_colour_enabled_respects_no_color_clicolor_and_dumb_term(monkeypatch):
    monkeypatch.setenv("TERM", "xterm-256color")
    assert color_enabled(stream=TTY()) is True
    assert color_enabled(stream=Pipe()) is False

    monkeypatch.setenv("NO_COLOR", "1")
    assert color_enabled(stream=TTY()) is False
    monkeypatch.delenv("NO_COLOR")

    monkeypatch.setenv("CLICOLOR", "0")
    assert color_enabled(stream=TTY()) is False
    monkeypatch.delenv("CLICOLOR")

    monkeypatch.setenv("TERM", "dumb")
    assert color_enabled(stream=TTY()) is False


def test_colour_is_off_when_isatty_raises():
    assert color_enabled(stream=Rude()) is False


# --- untrusted input ------------------------------------------------------


def test_a_version_string_cannot_smuggle_escape_codes():
    rendered = render_splash(color=False, width=80, version="1.0\x1b[31mRED")
    assert "\x1b" not in rendered


def test_a_blank_version_falls_back_rather_than_rendering_empty():
    rendered = render_splash(color=False, width=80, version="   ")
    assert "v0.0.0" in rendered


def test_a_long_version_cannot_widen_the_panel():
    rendered = render_splash(color=False, width=80, version="9" * 400)
    assert max(widths(rendered)) == 80


def test_a_long_version_cannot_break_the_bloom():
    """The version line shares its row with the mark, so it must clip there."""
    rendered = render_splash(color=False, width=80, version="9" * 400)
    assert BLOOM[4] in rendered


# --- JSON mode ------------------------------------------------------------


def test_splash_json_is_one_key_and_free_of_escapes():
    payload = json.loads(render_splash_json(width=80, version=VERSION))
    assert set(payload) == {"rendered"}
    assert "\x1b" not in payload["rendered"]
    assert TAGLINE in payload["rendered"]
    assert BLOOM[4] in payload["rendered"]


def test_splash_json_matches_the_uncoloured_render():
    payload = json.loads(render_splash_json(width=72, version=VERSION))
    assert payload["rendered"] == render_splash(color=False, width=72, version=VERSION)


# --- width resolution -----------------------------------------------------


def test_splash_width_prefers_an_explicit_value():
    assert splash_width(64) == 64
    assert splash_width(-5) == 1


def test_splash_width_falls_back_to_the_terminal_size(monkeypatch):
    import shutil

    monkeypatch.setattr(
        shutil, "get_terminal_size", lambda _default: type("S", (), {"columns": 93})()
    )
    assert splash_width() == 93
