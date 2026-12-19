"""The docs are part of the product, so they are tested like the product.

An agent reads SKILL.md and acts on it. A person reads docs/commands.md
and types what it says. A command that ships without a section, or an
error code the host can emit but no document explains, is a defect.
"""

from __future__ import annotations

import re

import pytest

from photoctl.capability_policy import HOSTED_COMMANDS, LOCAL_COMMANDS
from photoctl.mcp.catalog import MCP_TOOL_NAMES

ALL_COMMANDS = sorted(LOCAL_COMMANDS | HOSTED_COMMANDS)
MARKDOWN_LINK = re.compile(r"\[[^\]]*\]\(([^)]+)\)")
DOC_FILES = (
    "README.md",
    "SKILL.md",
    "CONTRIBUTING.md",
    "SECURITY.md",
    "CHANGELOG.md",
    "docs/architecture.md",
    "docs/capability-matrix.md",
    "docs/claude-code.md",
    "docs/commands.md",
    "docs/constraints.md",
    "docs/hermes.md",
    "docs/install.md",
    "docs/mcp.md",
    "docs/permissions.md",
)


def swift_error_codes(repo_root) -> set[str]:
    source = (repo_root / "native/Sources/PhotoCTLCore/Errors.swift").read_text()
    body = source[source.find("public var code: String") :]
    return set(re.findall(r'return "([a-z_]+)"', body))


def python_error_codes(repo_root) -> set[str]:
    found: set[str] = set()
    for path in (repo_root / "photoctl").rglob("*.py"):
        text = path.read_text()
        found |= set(re.findall(r'code="([a-z_]+)"', text))
        found |= set(re.findall(r'"code": "([a-z_]+)"', text))
        found |= set(re.findall(r'_CODE = "([a-z_]+)"', text))
    return found


# --- every command is documented -----------------------------------------


@pytest.mark.parametrize("command", ALL_COMMANDS)
def test_every_command_has_its_own_section(repo_root, command):
    commands_doc = (repo_root / "docs/commands.md").read_text()
    assert f"### `{command}`" in commands_doc


def test_no_section_documents_a_command_that_does_not_exist(repo_root):
    commands_doc = (repo_root / "docs/commands.md").read_text()
    headings = set(re.findall(r"^### `([a-z-]+)`", commands_doc, re.M))
    assert headings <= set(ALL_COMMANDS)


@pytest.mark.parametrize("command", sorted(HOSTED_COMMANDS))
def test_every_hosted_command_is_in_the_agent_examples(repo_root, command):
    commands_doc = (repo_root / "docs/commands.md").read_text()
    section = commands_doc[commands_doc.find("## Agent examples") :]
    assert f"photoctl {command}" in section


# --- every error code is documented --------------------------------------


def test_every_code_the_host_can_emit_is_in_the_skill_table(repo_root):
    skill = (repo_root / "SKILL.md").read_text()
    missing = sorted(
        code for code in swift_error_codes(repo_root) if f'"{code}"' not in skill
    )
    assert missing == []


def test_every_code_the_client_can_emit_is_in_the_skill_table(repo_root):
    skill = (repo_root / "SKILL.md").read_text()
    missing = sorted(
        code for code in python_error_codes(repo_root) if f'"{code}"' not in skill
    )
    assert missing == []


def test_the_error_table_tells_the_agent_what_to_do(repo_root):
    """Every row carries a Signal, a Meaning and an Action."""
    skill = (repo_root / "SKILL.md").read_text()
    table = skill[skill.find("## Errors") :]
    rows = [line for line in table.splitlines() if line.startswith("| `code:")]
    assert len(rows) >= 15
    for row in rows:
        cells = [cell.strip() for cell in row.strip("|").split("|")]
        assert len(cells) == 3
        assert all(cells)


def test_no_error_code_is_documented_twice(repo_root):
    skill = (repo_root / "SKILL.md").read_text()
    table = skill[skill.find("## Errors") :]
    codes = re.findall(r'\| `code: "([a-z_]+)"`', table)
    assert len(codes) == len(set(codes))


# --- the agent contract ---------------------------------------------------


def test_the_skill_has_frontmatter_an_agent_can_route_on(repo_root):
    lines = (repo_root / "SKILL.md").read_text().splitlines()
    assert lines[0] == "---"
    closing = lines.index("---", 1)
    frontmatter = "\n".join(lines[1:closing])
    assert "name: photoctl" in frontmatter
    assert re.search(r"^description: \S", frontmatter, re.M)


def test_the_packaged_skill_copy_matches_the_source(repo_root):
    """`skills/photoctl/SKILL.md` is a copy, and copies drift."""
    assert (repo_root / "SKILL.md").read_bytes() == (
        repo_root / "skills/photoctl/SKILL.md"
    ).read_bytes()


def test_the_skill_the_server_serves_matches_the_plugin_skill(repo_root):
    """The MCP server serves `photoctl/skills/photos/SKILL.md`, because the
    installed client is the package. The Claude Code plugin ships a copy."""
    assert (repo_root / "photoctl/skills/photos/SKILL.md").read_bytes() == (
        repo_root / "plugins/claude-code/skills/photos/SKILL.md"
    ).read_bytes()


def test_the_served_skill_names_only_real_tools_and_fits_claude_code(repo_root):
    text = (repo_root / "photoctl/skills/photos/SKILL.md").read_text()
    named = set(re.findall(r"\bphotoctl_[a-z_]+", text))
    assert named and named <= set(MCP_TOOL_NAMES)
    assert len(text.encode()) < 100_000  # Claude Code's limit for one skill file


@pytest.mark.parametrize("tool", sorted(MCP_TOOL_NAMES))
def test_every_mcp_tool_is_named_in_the_skill(repo_root, tool):
    assert tool in (repo_root / "SKILL.md").read_text()


@pytest.mark.parametrize("tool", sorted(MCP_TOOL_NAMES))
def test_every_mcp_tool_is_named_in_the_mcp_doc(repo_root, tool):
    assert tool in (repo_root / "docs/mcp.md").read_text()


# --- links ----------------------------------------------------------------


@pytest.mark.parametrize("name", DOC_FILES)
def test_every_relative_link_resolves(repo_root, name):
    path = repo_root / name
    broken = []
    for target in MARKDOWN_LINK.findall(path.read_text()):
        if target.startswith(("http://", "https://", "#", "mailto:")):
            continue
        resolved = (path.parent / target.split("#")[0]).resolve()
        if not resolved.exists():
            broken.append(target)
    assert broken == []


# --- shell examples are real ---------------------------------------------


@pytest.mark.parametrize("name", ["README.md", "SKILL.md", "docs/commands.md"])
def test_every_photoctl_example_names_a_real_command(repo_root, name):
    text = (repo_root / name).read_text()
    unknown = set()
    for line in text.splitlines():
        stripped = line.strip().lstrip("$ ").strip()
        if not stripped.startswith("photoctl "):
            continue
        rest = stripped[len("photoctl ") :].split()
        word = next((item for item in rest if not item.startswith("-")), None)
        if word and word not in ALL_COMMANDS:
            unknown.add(word)
    assert unknown == set()
