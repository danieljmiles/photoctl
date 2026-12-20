"""Exercise the real install and uninstall scripts with isolated service doubles."""

import os
from pathlib import Path
import shutil
import subprocess
import sys

import pytest


def executable(path: Path, text: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text)
    path.chmod(0o755)


def staged_checkout(repo_root: Path, tmp_path: Path, failure: str | None = None) -> Path:
    """A checkout whose build and health steps are doubles; install.sh is the real one."""
    source = tmp_path / "source"
    source.mkdir()
    # Never register a fixture app with macOS; all launchctl calls below go to
    # the test double. The rest is the shipped install script, including rollback.
    script = (repo_root / "install.sh").read_text().replace(
        'LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"',
        'LSREGISTER="/usr/bin/true"',
    )
    (source / "install.sh").write_text(script)
    for name in ("native/Package.swift", "native/Sources/PhotoCTLCapabilityHost/Info.plist",
                 "native/Sources/PhotoCTLCapabilityHost/Host.entitlements",
                 "launchagent/net.macstories.photoctl.capability-host.plist"):
        destination = source / name
        destination.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(repo_root / name, destination)
    shutil.copytree(repo_root / "assets/PhotoCTL.icon", source / "assets/PhotoCTL.icon")
    product = source / "host"
    executable(product, "#!/bin/sh\nexit 0\n")
    executable(source / "scripts/build_capability_host.sh", f'#!/bin/sh\nprintf "%s\\n" "{product}"\n')
    client = source / "photoctl"
    client.mkdir()
    (client / "__init__.py").write_text('GENERATION = "new"\n')
    (client / "install_health.py").write_text(
        f'def wait_for_host():\n    {"raise RuntimeError(chr(72))" if failure == "host" else "pass"}\n'
        f'def reload_endpoint():\n    {"raise RuntimeError(chr(69))" if failure == "endpoint" else "pass"}\n'
    )
    return source


@pytest.mark.parametrize("failure", ["host", "endpoint", None])
def test_upgrade_commits_only_after_host_health_and_preserves_user_state(
    repo_root, tmp_path, monkeypatch, failure,
):
    source = staged_checkout(repo_root, tmp_path, failure)
    client = source / "photoctl"
    assert client.is_dir()
    prefix = tmp_path / "prefix"
    binary = prefix / "bin/photoctl"
    executable(binary, "#!/bin/sh\necho old\n")
    old_app = prefix / "Applications/PhotoCTL Capability Host.app"
    old_app.mkdir(parents=True)
    (old_app / "old-generation").write_text("old")
    support = Path(os.environ["PHOTOCTL_SUPPORT_DIR"])
    old_client = support / "python/photoctl"
    old_client.mkdir(parents=True)
    (old_client / "__init__.py").write_text('GENERATION = "old"\n')
    index = support / "id-index.json"
    index.write_text('{"preserve":"numeric IDs"}')
    config = Path(os.environ["PHOTOCTL_CONFIG_DIR"])
    config.mkdir(parents=True)
    prefs = config / "config.json"
    prefs.write_text('{"preserve":"preferences"}')
    agent = prefix / "Library/LaunchAgents/net.macstories.photoctl.capability-host.plist"
    agent.parent.mkdir(parents=True)
    agent.write_text("old agent")
    fakebin = tmp_path / "fakebin"
    log = tmp_path / "launchctl.log"
    executable(fakebin / "codesign", "#!/bin/sh\nexit 0\n")
    # `print` fails once a job is gone, which is what the installer waits for.
    executable(fakebin / "launchctl", f'#!/bin/sh\nprintf "%s\\n" "$*" >> "{log}"\n[ "$1" != print ]\n')
    monkeypatch.setenv("PATH", str(fakebin) + os.pathsep + os.environ["PATH"])
    monkeypatch.setenv("PHOTOCTL_CODESIGN_IDENTITY", "-")
    monkeypatch.setenv("PHOTOCTL_PYTHON", sys.executable)
    monkeypatch.delenv("PHOTOCTL_SKIP_LAUNCHSERVICES", raising=False)
    result = subprocess.run(["bash", str(source / "install.sh"), "--from-source"],
                            capture_output=True, text=True, timeout=30)
    assert (result.returncode != 0) == bool(failure), result.stdout + result.stderr
    assert index.read_text() == '{"preserve":"numeric IDs"}'
    assert prefs.read_text() == '{"preserve":"preferences"}'
    if failure == "host":
        assert binary.read_text() == "#!/bin/sh\necho old\n"
        assert (old_app / "old-generation").read_text() == "old"
        assert (old_client / "__init__.py").read_text() == 'GENERATION = "old"\n'
        assert agent.read_text() == "old agent"
        assert log.read_text().count("bootstrap ") == 2  # New attempt, then restored host.
    else:
        assert (old_client / "__init__.py").read_text() == 'GENERATION = "new"\n'
        # The launcher never writes bytecode, so the installer has to.
        assert list((old_client / "__pycache__").glob("__init__.*.pyc"))
        assert not (old_app / "old-generation").exists()
        assert log.read_text().count("bootstrap ") == 1
        if failure:
            assert "PhotoCTL is installed, but its remote endpoint did not reload" in result.stderr
    assert not list(tmp_path.rglob("*.photoctl-transaction-backup"))


@pytest.mark.parametrize("arguments", [[], ["--from-source"]])
def test_a_folder_at_the_launcher_path_is_refused_and_kept(repo_root, tmp_path, monkeypatch, arguments):
    """A checkout cloned into ~/bin sits where the launcher goes. Installing
    deleted it. With no option, the refusal has to come before the download."""
    source = staged_checkout(repo_root, tmp_path)
    work = tmp_path / "prefix/bin/photoctl/notes.txt"
    work.parent.mkdir(parents=True)
    work.write_text("uncommitted work")
    fakebin = tmp_path / "fakebin"
    executable(fakebin / "codesign", "#!/bin/sh\nexit 0\n")
    executable(fakebin / "launchctl", '#!/bin/sh\n[ "$1" != print ]\n')
    monkeypatch.setenv("PATH", str(fakebin) + os.pathsep + os.environ["PATH"])
    monkeypatch.setenv("PHOTOCTL_CODESIGN_IDENTITY", "-")
    monkeypatch.setenv("PHOTOCTL_PYTHON", sys.executable)
    result = subprocess.run(["bash", str(source / "install.sh"), *arguments],
                            capture_output=True, text=True, timeout=30)
    assert work.exists(), "the installer deleted the folder"
    assert result.returncode != 0
    assert "is a folder" in result.stderr


def test_a_signing_marker_this_mac_cannot_use_is_ignored(repo_root, tmp_path, monkeypatch):
    """A release install records the publisher's Developer ID in the marker.

    A contributor's next `--from-source` build read it back and failed in
    codesign, after compiling the whole host. Nobody else holds that key.
    """
    source = staged_checkout(repo_root, tmp_path)
    prefix = tmp_path / "prefix"
    marker = prefix / "bin/.photoctl-capability-host-signing-identity"
    marker.parent.mkdir(parents=True)
    marker.write_text("Developer ID Application: Someone Else (ABCDE12345)\n")
    fakebin = tmp_path / "fakebin"
    signed = tmp_path / "codesign.log"
    executable(fakebin / "codesign", f'#!/bin/sh\nprintf "%s\\n" "$*" >> "{signed}"\n')
    executable(fakebin / "launchctl", '#!/bin/sh\n[ "$1" != print ]\n')
    # A keychain with no identities at all.
    executable(fakebin / "security", '#!/bin/sh\necho "     0 valid identities found"\n')
    monkeypatch.setenv("PATH", str(fakebin) + os.pathsep + os.environ["PATH"])
    monkeypatch.delenv("PHOTOCTL_CODESIGN_IDENTITY", raising=False)
    monkeypatch.setenv("PHOTOCTL_PYTHON", sys.executable)
    monkeypatch.delenv("PHOTOCTL_SKIP_LAUNCHSERVICES", raising=False)
    result = subprocess.run(["bash", str(source / "install.sh"), "--from-source"],
                            capture_output=True, text=True, timeout=30)
    assert result.returncode == 0, result.stdout + result.stderr
    assert "Someone Else" not in signed.read_text()
    assert "--sign -" in signed.read_text()


def test_a_source_build_is_signed_with_the_hardened_runtime(repo_root, tmp_path, monkeypatch):
    """Without it, DYLD_INSERT_LIBRARIES loads any code into the host, and
    that code runs with the host's Photos grant, writes included."""
    source = staged_checkout(repo_root, tmp_path)
    fakebin = tmp_path / "fakebin"
    signed = tmp_path / "codesign.log"
    executable(fakebin / "codesign", f'#!/bin/sh\nprintf "%s\\n" "$*" >> "{signed}"\n')
    executable(fakebin / "launchctl", '#!/bin/sh\n[ "$1" != print ]\n')
    executable(fakebin / "security", '#!/bin/sh\necho "     0 valid identities found"\n')
    monkeypatch.setenv("PATH", str(fakebin) + os.pathsep + os.environ["PATH"])
    monkeypatch.delenv("PHOTOCTL_CODESIGN_IDENTITY", raising=False)
    monkeypatch.setenv("PHOTOCTL_PYTHON", sys.executable)
    result = subprocess.run(["bash", str(source / "install.sh"), "--from-source"],
                            capture_output=True, text=True, timeout=30)
    assert result.returncode == 0, result.stdout + result.stderr
    sign = next(line for line in signed.read_text().splitlines() if line.startswith("--force"))
    assert "--options runtime" in sign
    assert "Host.entitlements" in sign


def uninstall(repo_root: Path, tmp_path: Path, *arguments: str, **environment: str) -> subprocess.CompletedProcess:
    """Run the real uninstall.sh against a throwaway home and prefix."""
    fakebin = tmp_path / "fakebin"
    for tool in ("launchctl", "security"):
        executable(fakebin / tool, "#!/bin/sh\nexit 0\n")
    env = {
        "PATH": str(fakebin) + os.pathsep + os.environ["PATH"],
        "HOME": str(tmp_path / "home"),
        "PREFIX": str(tmp_path / "prefix"),
        **environment,
    }
    return subprocess.run(["/bin/bash", str(repo_root / "uninstall.sh"), *arguments],
                          capture_output=True, text=True, env=env, timeout=30)


def test_an_isolated_uninstall_leaves_the_real_config_directory_alone(repo_root, tmp_path):
    """The config directory follows $HOME, not PREFIX.

    `PREFIX=/tmp/x PHOTOCTL_SKIP_LAUNCHSERVICES=1 ./uninstall.sh` is the
    documented way to try an uninstall. It deleted the real preferences.
    """
    real = tmp_path / "home/.config/photoctl/config.json"
    real.parent.mkdir(parents=True)
    real.write_text("{}")
    (tmp_path / "prefix/bin").mkdir(parents=True)
    result = uninstall(repo_root, tmp_path, PHOTOCTL_SKIP_LAUNCHSERVICES="1")
    assert result.returncode == 0, result.stderr
    assert real.exists()

    chosen = tmp_path / "elsewhere/photoctl"
    chosen.mkdir(parents=True)
    result = uninstall(repo_root, tmp_path, PHOTOCTL_SKIP_LAUNCHSERVICES="1", PHOTOCTL_CONFIG_DIR=str(chosen))
    assert result.returncode == 0, result.stderr
    assert not chosen.exists()


def test_uninstall_shows_why_remote_access_could_not_be_removed(repo_root, tmp_path):
    client = tmp_path / "prefix/bin/photoctl"
    executable(client, '#!/bin/sh\n[ "$1" = --version ] && exit 0\necho "tailscale: the serve mount is locked"\nexit 1\n')
    result = uninstall(repo_root, tmp_path)
    assert result.returncode == 1
    assert "the serve mount is locked" in result.stderr
    assert client.exists()


def test_uninstall_finishes_when_the_command_itself_cannot_run(repo_root, tmp_path):
    """A launcher whose Python is gone can never withdraw the mount, so
    refusing to go on left no way to uninstall."""
    client = tmp_path / "prefix/bin/photoctl"
    executable(client, "#!/bin/sh\nexec /nonexistent/python3 \"$@\"\n")
    result = uninstall(repo_root, tmp_path)
    assert result.returncode == 0, result.stderr
    assert "tailscale serve --https=443 --set-path=/photoctl off" in result.stderr
    assert not client.exists()
