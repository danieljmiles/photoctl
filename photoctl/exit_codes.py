"""The one place PhotoCTL decides what a failure exits with.

Two layers can refuse the same mistake. The Python client parses the
command line; the signed Capability Host parses it again on the far side
of the socket. A rule keyed on which layer noticed gives one mistake two
different exit codes -- `photoctl show 26 26` exited 2 and `photoctl
show -1` exited 1, and both are the same kind of error. So the rule is
keyed on the error code instead, and PhotoCTLCore.PhotoCTLError.exitCode
in the host applies the same one. tests/test_exit_codes.py holds the two
sides together.

A usage code means the command line was wrong: exit 2. Everything else
means the command line was fine and the work failed: exit 1. That
includes `read_only`, which is the product promise rather than a
malformed argument, and every `capability_host_*` code.

`invalid_cursor` is a usage code: the `--cursor` value is not one a page
of this query returned. A cursor refused because the library changed is
`stale_cursor`, and exits 1: the command line was fine.
"""

from __future__ import annotations

USAGE_EXIT_CODE = 2
FAILURE_EXIT_CODE = 1

USAGE_CODES = frozenset(
    {
        "unknown_command",
        "missing_argument",
        "invalid_argument",
        "invalid_cursor",
    }
)


def exit_code_for(code: str | None) -> int:
    """Return the process exit code PhotoCTL uses for `code`."""

    return USAGE_EXIT_CODE if code in USAGE_CODES else FAILURE_EXIT_CODE


__all__ = ["FAILURE_EXIT_CODE", "USAGE_CODES", "USAGE_EXIT_CODE", "exit_code_for"]
