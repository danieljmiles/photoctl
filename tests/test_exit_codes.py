"""The exit-code convention, and the two halves agreeing on it.

PhotoCTL refuses the same mistake in two places: the Python parser here,
and the signed Capability Host across the socket. Before this file, the
layer that noticed decided the exit code, so `photoctl show 26 26` exited
2 and `photoctl show -1` exited 1 for the same class of error. The rule
is now keyed on the error code, and these tests hold both halves to it.
"""

from __future__ import annotations

import re

import pytest

from photoctl.exit_codes import (
    FAILURE_EXIT_CODE,
    USAGE_CODES,
    USAGE_EXIT_CODE,
    exit_code_for,
)

ERRORS_SWIFT = "native/Sources/PhotoCTLCore/Errors.swift"


def swift_usage_codes(repo_root) -> set[str]:
    """Return the codes PhotoCTLError.exitCode answers 2 for."""

    source = (repo_root / ERRORS_SWIFT).read_text()

    cases = dict(re.findall(r"case \.(\w+): return \"([a-z_]+)\"", source))
    assert cases, "no case-to-code mapping found in Errors.swift"

    body = source[source.find("public var exitCode: Int32") :]
    match = re.search(r"case ([^\n]+):\n\s*return 2", body)
    assert match, "no exit-code-2 arm found in Errors.swift"

    names = re.findall(r"\.(\w+)", match.group(1))
    return {cases[name] for name in names}


# --- the rule -------------------------------------------------------------


@pytest.mark.parametrize(
    "code",
    [
        "read_only",
        "not_found",
        "ambiguous_album",
        "preview_unavailable",
        "capability_host_unavailable",
        "capability_host_unhealthy",
        "capability_host_timeout",
        "protocol_mismatch",
        "deadline_exceeded",
        "authorization_denied",
        "a_code_added_later",
        None,
    ],
)
def test_every_other_code_exits_one(code):
    """`read_only` included: it is the product promise, not a malformed argument."""
    assert exit_code_for(code) == FAILURE_EXIT_CODE


@pytest.mark.parametrize("code", ["unknown_command", "missing_argument", "invalid_argument", "invalid_cursor"])
def test_a_usage_code_exits_two(code):
    assert exit_code_for(code) == USAGE_EXIT_CODE


# --- the client and the host agree ---------------------------------------


def test_the_host_exits_two_for_exactly_the_client_usage_codes(repo_root):
    assert swift_usage_codes(repo_root) == set(USAGE_CODES)
