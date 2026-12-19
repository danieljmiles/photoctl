from __future__ import annotations

import argparse
import re
from pathlib import Path

import pytest

from photoctl.capability_policy import (
    HOSTED_COMMANDS,
    LOCAL_COMMANDS,
    MCP_RUN_ALLOWLIST,
    WRITE_VERBS,
    CapabilityPolicyError,
    validate_hosted_argv,
    validate_mcp_run_argv,
)

POLICY = Path(__file__).resolve().parents[1] / "native" / "Sources" / "PhotoCTLCore" / "Policy.swift"


def _swift_string_set(name: str) -> set[str]:
    match = re.search(rf"public static let {name}: Set<String> = \[((?:.|\n)*?)\]", POLICY.read_text())
    assert match, f"{name} not found in Policy.swift"
    return set(re.findall(r'"([^"]+)"', match.group(1)))


def test_the_client_and_the_host_classify_commands_the_same_way():
    assert LOCAL_COMMANDS == _swift_string_set("localCommands")
    assert HOSTED_COMMANDS == _swift_string_set("hostedCommands")
    assert WRITE_VERBS == _swift_string_set("writeCommands")
    assert not LOCAL_COMMANDS & HOSTED_COMMANDS
    # Export writes new files, never the library; it is not a write verb.
    assert "export" not in WRITE_VERBS


def test_the_parser_registers_exactly_the_classified_commands():
    from photoctl.cli import build_parser

    subcommands = next(
        action for action in build_parser()._actions if isinstance(action, argparse._SubParsersAction)
    )
    assert set(subcommands.choices) == LOCAL_COMMANDS | HOSTED_COMMANDS


def test_hosted_argv_rejects_writes_and_local_verbs():
    assert validate_hosted_argv(["recent", "--limit", "2", "--json"])[0] == "recent"
    with pytest.raises(CapabilityPolicyError, match="read_only"):
        validate_hosted_argv(["favorite"])
    with pytest.raises(CapabilityPolicyError):
        validate_hosted_argv(["doctor"])


def test_mcp_run_accepts_reads_and_refuses_everything_else():
    assert validate_mcp_run_argv(["stats"]) == ["stats"]
    assert MCP_RUN_ALLOWLIST == HOSTED_COMMANDS | {"doctor", "capabilities"}
    for refused in (LOCAL_COMMANDS - MCP_RUN_ALLOWLIST) | WRITE_VERBS | {"teleport"}:
        with pytest.raises(CapabilityPolicyError):
            validate_mcp_run_argv([refused])
    with pytest.raises(CapabilityPolicyError):
        validate_mcp_run_argv(["--json"])

