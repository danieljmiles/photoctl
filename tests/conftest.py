"""Test isolation for the PhotoCTL suite.

No test may reach the live Capability Host, the live id index, or the
maintainer's own preferences. Every path PhotoCTL resolves from the
environment is redirected into the per-test temp directory, so a test that
forgets to patch something fails loudly instead of touching real state.
"""

from __future__ import annotations

import pytest


@pytest.fixture(autouse=True)
def isolated_support_dir(tmp_path, monkeypatch):
    """Redirect the Application Support directory, id index and socket."""
    support = tmp_path / "support"
    support.mkdir(mode=0o700)
    monkeypatch.setenv("PHOTOCTL_SUPPORT_DIR", str(support))
    monkeypatch.setenv(
        "PHOTOCTL_CAPABILITY_HOST_SOCKET", str(support / "capability-host.sock")
    )
    return support


@pytest.fixture(autouse=True)
def isolated_config_dir(tmp_path, monkeypatch):
    """Keep `photoctl mcp install` out of the real ~/.config/photoctl."""
    config = tmp_path / "config"
    monkeypatch.setenv("PHOTOCTL_CONFIG_DIR", str(config))
    monkeypatch.setenv("XDG_CONFIG_HOME", str(tmp_path / "xdg"))
    return config


@pytest.fixture(autouse=True)
def isolated_install_prefix(tmp_path, monkeypatch):
    """Point every install path at a disposable prefix."""
    prefix = tmp_path / "prefix"
    monkeypatch.setenv("PREFIX", str(prefix))
    monkeypatch.setenv("PHOTOCTL_BIN_DIR", str(prefix / "bin"))
    monkeypatch.setenv("PHOTOCTL_APP_DIR", str(prefix / "Applications"))
    monkeypatch.setenv(
        "PHOTOCTL_LAUNCH_AGENT_DIR", str(prefix / "Library" / "LaunchAgents")
    )
    return prefix


@pytest.fixture(autouse=True)
def deterministic_terminal(monkeypatch):
    """Colour and image decisions must come from the test, not the runner."""
    monkeypatch.delenv("NO_COLOR", raising=False)
    monkeypatch.delenv("CLICOLOR", raising=False)
    monkeypatch.delenv("PHOTOCTL_IMAGE_MODE", raising=False)
    monkeypatch.setenv("TERM", "xterm-256color")


@pytest.fixture
def repo_root():
    """The checkout under test."""
    from pathlib import Path

    return Path(__file__).resolve().parent.parent


@pytest.fixture(autouse=True)
def isolated_keychain(monkeypatch):
    """Unit tests must never read or modify the login Keychain."""
    from photoctl.mcp import credentials
    values = {}
    monkeypatch.setattr(credentials, "read", lambda path: values.get(str(path)))
    monkeypatch.setattr(credentials, "write", lambda path, value: values.__setitem__(str(path), value))
    return values
