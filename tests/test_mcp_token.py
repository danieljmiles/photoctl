"""`photoctl mcp token --rotate` has to shut the old token out at once.

The Tailscale endpoint is a LaunchAgent that reads its token when it
starts. Rotating only rewrote the file, so the running endpoint kept
accepting the old token, and refusing the new one, until the next login.
"""

from __future__ import annotations

import json
import subprocess

import pytest

from photoctl.cli import main
from photoctl.mcp import http_transport
from photoctl.mcp import credentials, tailscale


@pytest.fixture
def endpoint(tmp_path, monkeypatch):
    monkeypatch.setenv("PHOTOCTL_CONFIG_DIR", str(tmp_path / "config"))
    state = {"loaded": True, "restart_works": True, "restarts": 0}

    def fake_status():
        return {"loaded": state["loaded"], "running": state["loaded"]}

    def fake_restart():
        state["restarts"] += 1
        return state["restart_works"]

    monkeypatch.setattr(http_transport, "http_agent_status", fake_status)
    monkeypatch.setattr(http_transport, "restart_http_agent", fake_restart)
    return state


def _token(capsys, *argv):
    code = main(["mcp", "token", *argv, "--json"])
    return code, json.loads(capsys.readouterr().out)


def test_rotating_restarts_a_running_endpoint(endpoint, capsys):
    _token(capsys)
    before = http_transport.ensure_http_config()["token"]
    code, after = _token(capsys, "--rotate")
    assert code == 0
    assert http_transport.ensure_http_config()["token"] != before
    assert "token" not in after
    assert after["storage"] == "keychain"
    assert after["endpointRestarted"] is True
    assert after["ok"] is True
    assert endpoint["restarts"] == 1


def test_a_failed_restart_says_the_old_token_still_works(endpoint, capsys):
    endpoint["restart_works"] = False
    code, payload = _token(capsys, "--rotate")
    assert code == 1
    assert payload["ok"] is False
    assert payload["endpointRestarted"] is False
    assert "still accepts the old token" in payload["error"]


def test_a_failed_restart_is_on_stderr_in_text_mode(endpoint, capsys):
    endpoint["restart_works"] = False
    assert main(["mcp", "token", "--rotate"]) == 1
    captured = capsys.readouterr()
    assert captured.out.strip() == ""
    assert "still accepts the old token" in captured.err


def test_rotating_with_no_endpoint_running_restarts_nothing(endpoint, capsys):
    endpoint["loaded"] = False
    code, payload = _token(capsys, "--rotate")
    assert code == 0
    assert payload["ok"] is True
    assert payload["endpointRestarted"] is False
    assert endpoint["restarts"] == 0


def test_inspecting_the_token_restarts_nothing(endpoint, capsys):
    # `mcp token` no longer creates an endpoint, so there has to be one to inspect.
    http_transport.ensure_http_config()
    code, payload = _token(capsys)
    assert payload["configured"] is True
    assert code == 0
    assert "endpointRestarted" not in payload
    assert endpoint["restarts"] == 0


def test_old_file_is_migrated_only_after_keychain_accepts_it(tmp_path, monkeypatch):
    path = tmp_path / "mcp-http.json"
    original = json.dumps({"token": "legacy-private-token", "port": 7364})
    path.write_text(original)
    real_write = credentials.write

    def locked(*args):
        raise credentials.CredentialError("Keychain locked")

    monkeypatch.setattr(credentials, "write", locked)
    with pytest.raises(credentials.CredentialError):
        http_transport.ensure_http_config(path=path)
    assert path.read_text() == original
    monkeypatch.setattr(credentials, "write", real_write)
    migrated = http_transport.ensure_http_config(path=path)
    assert migrated["token"] == "legacy-private-token"
    assert credentials.read(path) == migrated["token"]
    assert "legacy-private-token" not in path.read_text()
    assert json.loads(path.read_text())["tokenStorage"] == "keychain"
    assert path.stat().st_mode & 0o777 == 0o600


def test_missing_keychain_item_does_not_silently_rotate(tmp_path):
    path = tmp_path / "mcp-http.json"
    path.write_text(json.dumps({"tokenStorage": "keychain", "port": 7364}))
    with pytest.raises(credentials.CredentialError, match="missing from Keychain"):
        http_transport.ensure_http_config(path=path)


def test_config_and_commands_never_include_the_token(endpoint, capsys, monkeypatch):
    config = http_transport.ensure_http_config()
    token = config["token"]
    config["tailscale"] = {"hostname": "mac.tailnet.ts.net"}
    http_transport.save_http_config(config)
    for argv in (["mcp", "token"], ["mcp", "token", "--json"],
                 ["mcp", "config", "--format", "tailscale"],
                 ["mcp", "config", "--format", "tailscale", "--json"]):
        assert main(argv) == 0
        output = capsys.readouterr()
        assert token not in output.out + output.err
    assert token not in json.dumps(tailscale.remote_snippets(config))
    seen = []

    def copy(argv, **kwargs):
        seen.append((argv, kwargs))
        return subprocess.CompletedProcess(argv, 0)

    monkeypatch.setattr(subprocess, "run", copy)
    assert main(["mcp", "token", "--copy", "--json"]) == 0
    assert token not in capsys.readouterr().out
    assert seen[0][0][:3] == ["/usr/bin/osascript", "-l", "JavaScript"]
    assert token not in seen[0][0]
    assert seen[0][1]["input"] == token
    # Out of clipboard history.
    assert "org.nspasteboard.ConcealedType" in seen[0][0][-1]


def test_public_funnel_is_rejected_before_install(monkeypatch):
    monkeypatch.setattr(tailscale, "_run", lambda *a, **k: subprocess.CompletedProcess(
        [], 0, json.dumps({"AllowFunnel": {"mac.ts.net:443": True}})))
    with pytest.raises(tailscale.TailnetError, match="publicly"):
        tailscale.require_private_serve()


def test_status_reports_funnel_turned_on_after_setup(monkeypatch):
    serve = {"AllowFunnel": {"mac.ts.net:443": True},
             "Web": {"mac.ts.net:443": {"Handlers": {"/photoctl": {"Proxy": "http://127.0.0.1:7364"}}}}}
    monkeypatch.setattr(tailscale, "tailscale_status", lambda: {"installed": True, "ready": True, "dnsName": "mac.ts.net", "https": True})
    monkeypatch.setattr(tailscale, "load_http_config", lambda: {"port": 7364, "tailscale": {"hostname": "mac.ts.net"}})
    monkeypatch.setattr(tailscale, "http_agent_status", lambda: {"running": True})
    monkeypatch.setattr(tailscale, "http_health", lambda config: {"ok": True})
    monkeypatch.setattr(tailscale, "_run", lambda *a, **k: subprocess.CompletedProcess([], 0, json.dumps(serve)))
    view = tailscale.overview()
    assert view["active"] is False
    assert "publicly" in tailscale.state_text(view)


@pytest.mark.parametrize("port", [0, -1, 65536, True])
def test_invalid_ports_never_create_credentials(port, isolated_keychain):
    with pytest.raises(credentials.CredentialError):
        http_transport.ensure_http_config(port=port)
    assert not isolated_keychain


def test_parallel_setup_uses_one_credential(tmp_path):
    from concurrent.futures import ThreadPoolExecutor

    path = tmp_path / "mcp-http.json"
    with ThreadPoolExecutor(max_workers=8) as pool:
        tokens = list(pool.map(lambda _: http_transport.ensure_http_config(path=path)["token"], range(24)))
    assert len(set(tokens)) == 1
    assert credentials.read(path) == tokens[0]


def test_the_endpoint_service_reads_the_settings_folder_it_was_set_up_with(endpoint, tmp_path):
    """launchd starts it without the user's environment. It read the default
    folder, made its own token, and refused the one the user had copied."""

    from pathlib import Path

    environment = http_transport.http_agent_plist(Path("/x/photoctl"))["EnvironmentVariables"]
    assert environment["PHOTOCTL_CONFIG_DIR"] == str(tmp_path / "config")


def test_health_rejects_an_unrelated_service(monkeypatch):
    import io

    monkeypatch.setattr(http_transport.urllib.request, "urlopen", lambda *a, **k: io.BytesIO(b'{"ok":true}'))
    assert http_transport.http_health({})["ok"] is False


def test_failed_route_removal_is_not_success(monkeypatch):
    monkeypatch.setattr(tailscale, "_run", lambda *a, **k: subprocess.CompletedProcess([], 1))
    with pytest.raises(tailscale.TailnetError, match="Could not remove"):
        tailscale.withdraw_path(path="/photoctl")


@pytest.mark.parametrize("answers_first", [False, True])
def test_no_answer_from_tailscale_is_not_a_disconnect(endpoint, monkeypatch, capsys, answers_first):
    """With Tailscale quit, `uninstall` said "disconnected" and forgot the
    route. The same when it stops answering right after the withdrawal."""

    config = http_transport.ensure_http_config(port=7364)
    config["tailscale"] = {"hostname": "mac.tailnet.ts.net", "path": "/photoctl"}
    http_transport.save_http_config({key: value for key, value in config.items() if key != "token"})
    mounted = {"Web": {"mac:443": {"Handlers": {"/photoctl": {"Proxy": "http://127.0.0.1:7364"}}}}}
    replies = [json.dumps(mounted)] if answers_first else []

    def run(arguments, *, timeout):
        if "off" in arguments:
            return subprocess.CompletedProcess(arguments, 0, "", "")
        return subprocess.CompletedProcess(arguments, 0, replies.pop(), "") if replies else None

    monkeypatch.setattr(tailscale, "tailscale_path", lambda: "/usr/local/bin/tailscale")
    monkeypatch.setattr(tailscale, "_run", run)
    monkeypatch.setattr(tailscale, "remove_http_agent", lambda: pytest.fail("the service was stopped"))
    assert main(["mcp", "uninstall", "tailscale"]) == 1
    output = capsys.readouterr().out
    assert "disconnected" not in output
    assert "photoctl mcp uninstall tailscale" in output
    if not answers_first:  # With the app deleted, "Open Tailscale" is a dead end.
        assert f"delete {http_transport.http_config_path()}" in output
    assert http_transport.load_http_config()["tailscale"]["hostname"] == "mac.tailnet.ts.net"


def test_checking_the_token_never_creates_one(endpoint, capsys, isolated_keychain):
    """`mcp token` is a check. It used to write a config and a Keychain item."""

    code, payload = _token(capsys)
    assert code == 0
    assert payload["configured"] is False
    assert "photoctl mcp install tailscale" in payload["note"]
    assert http_transport.load_http_config() is None
    assert not isolated_keychain

    assert main(["mcp", "token", "--copy", "--json"]) == 1
    captured = capsys.readouterr()
    assert captured.out == ""
    error = json.loads(captured.err)
    assert error["code"] == "credential_error"
    assert "photoctl mcp install tailscale" in error["message"]
    assert not isolated_keychain


def test_an_unreadable_endpoint_config_is_an_error_object_on_stderr(endpoint, capsys):
    path = http_transport.http_config_path()
    path.write_text("{ not json")
    assert main(["mcp", "token", "--json"]) == 1
    captured = capsys.readouterr()
    assert captured.out == ""
    assert json.loads(captured.err)["code"] == "credential_error"


def test_remote_config_without_an_endpoint_is_an_error_object(endpoint, capsys):
    """It used to print one plain line on stderr, even with `--json`."""

    assert main(["mcp", "config", "--format", "tailscale", "--json", "--no-color"]) == 1
    captured = capsys.readouterr()
    assert captured.out == ""
    error = json.loads(captured.err)
    assert error["code"] == "credential_error"
    assert "photoctl mcp install tailscale" in error["message"]


HOST = "mac.tailnet.ts.net"
OURS = "http://127.0.0.1:7364"


def _fake_tailnet(monkeypatch, routes, funnel=()):
    """Tailscale with one `/photoctl` route per HTTPS port, and the endpoint service, in memory."""

    commands = []

    def run(arguments, *, timeout):
        if arguments == ["serve", "status", "--json"]:
            web = {f"{HOST}:{port}": {"Handlers": {"/photoctl": {"Proxy": target}}} for port, target in routes.items()}
            status = {"Web": web, "AllowFunnel": {f"{HOST}:{port}": True for port in funnel}}
            return subprocess.CompletedProcess(arguments, 0, json.dumps(status), "")
        commands.append(arguments)
        port = int(next(item for item in arguments if item.startswith("--https=")).partition("=")[2])
        if arguments[-1] == "off":
            del routes[port]
        else:
            routes[port] = arguments[-1]
        return subprocess.CompletedProcess(arguments, 0, "", "")

    monkeypatch.setattr(tailscale, "tailscale_status", lambda: {
        "installed": True, "ready": True, "dnsName": HOST, "https": True, "ips": []})
    monkeypatch.setattr(tailscale, "tailscale_path", lambda: "/usr/local/bin/tailscale")
    monkeypatch.setattr(tailscale, "_run", run)
    monkeypatch.setattr(tailscale, "install_http_agent", lambda launcher: {"ok": True})
    monkeypatch.setattr(tailscale, "remove_http_agent", lambda: {"removed": True})
    monkeypatch.setattr(tailscale, "http_agent_status", lambda: {"running": True})
    monkeypatch.setattr(tailscale, "http_health", lambda config: {"ok": True})
    monkeypatch.setattr(tailscale.time, "sleep", lambda seconds: None)
    return commands


def _set_up(**tailnet):
    """The settings an earlier `mcp install tailscale` left."""

    config = http_transport.ensure_http_config(port=7364)
    config["tailscale"] = {"hostname": HOST, "path": "/photoctl", **tailnet}
    http_transport.save_http_config({key: value for key, value in config.items() if key != "token"})


def test_a_new_port_moves_photoctls_own_mount(endpoint, monkeypatch, tmp_path):
    """The service moved to the new port, then the mount refused to follow."""

    _set_up()
    routes = {443: OURS}
    _fake_tailnet(monkeypatch, routes)

    result = tailscale.install(tmp_path / "photoctl", port=7400)

    assert result["ok"] is True, result.get("error")
    assert routes == {443: "http://127.0.0.1:7400"}

    routes[443] = "http://127.0.0.1:9999"
    refused = tailscale.install(tmp_path / "photoctl", port=7401)
    assert refused["ok"] is False
    assert "already serves http://127.0.0.1:9999" in refused["error"]


def test_a_failed_port_change_keeps_the_old_port_and_can_be_retried(endpoint, monkeypatch, tmp_path):
    """The new port was saved first, so a retry took PhotoCTL's own old mount
    for someone else's, and `uninstall` left it behind."""

    _set_up()
    routes = {443: OURS}
    _fake_tailnet(monkeypatch, routes)
    answering = tailscale._run
    monkeypatch.setattr(tailscale, "_run", lambda arguments, *, timeout: (
        answering(arguments, timeout=timeout) if "status" in arguments else None))

    assert tailscale.install(tmp_path / "photoctl", port=7400)["ok"] is False
    assert http_transport.load_http_config()["port"] == 7364

    monkeypatch.setattr(tailscale, "_run", answering)
    assert tailscale.install(tmp_path / "photoctl", port=7400)["ok"] is True
    assert routes == {443: "http://127.0.0.1:7400"}


def test_a_mount_with_a_trailing_slash_is_still_photoctls(endpoint, monkeypatch):
    _set_up()
    routes = {443: OURS + "/"}
    _fake_tailnet(monkeypatch, routes)

    assert tailscale.remove()["changed"] is True
    assert routes == {}
    assert "//health" not in tailscale.remote_snippets({"port": 7364})["curl"]


def test_without_an_https_port_the_route_and_the_settings_stay_as_they_were(endpoint, monkeypatch, tmp_path):
    _set_up()
    routes = {443: OURS}
    commands = _fake_tailnet(monkeypatch, routes)
    result = tailscale.install(tmp_path / "photoctl")
    assert result["ok"] and result["url"] == f"https://{HOST}/photoctl"
    assert commands == [["serve", "--bg", "--yes", "--https=443", "--set-path=/photoctl", OURS]]
    assert "httpsPort" not in http_transport.load_http_config()["tailscale"]


def test_the_https_port_moves_the_route_is_remembered_and_is_the_only_one_removed(endpoint, monkeypatch, tmp_path):
    _set_up()
    routes = {443: OURS, 9443: "http://127.0.0.1:9999"}
    commands = _fake_tailnet(monkeypatch, routes)

    result = tailscale.install(tmp_path / "photoctl", tailnet_port=8443)
    assert result["ok"] is True, result.get("error")
    assert result["url"] == f"https://{HOST}:8443/photoctl"
    assert routes == {8443: OURS, 9443: "http://127.0.0.1:9999"}
    assert [command[-1] for command in commands] == [OURS, "off"]  # The new one first.

    assert tailscale.install(tmp_path / "photoctl")["httpsPort"] == 8443
    assert tailscale.overview()["active"] is True
    assert f"https://{HOST}:8443/photoctl" in tailscale.state_text(tailscale.overview())

    routes[443] = OURS  # Someone's own, by hand: not the route PhotoCTL recorded.
    assert tailscale.remove()["changed"] is True
    assert routes == {443: OURS, 9443: "http://127.0.0.1:9999"}


@pytest.mark.parametrize("problem", ["another program's route", "Funnel", "no answer"])
def test_a_move_that_fails_leaves_the_old_route_working(endpoint, monkeypatch, tmp_path, problem):
    _set_up()
    routes = {443: OURS, **({8443: "http://127.0.0.1:9999"} if problem == "another program's route" else {})}
    before = dict(routes)
    _fake_tailnet(monkeypatch, routes, funnel=(8443,) if problem == "Funnel" else (10000,))
    if problem == "no answer":
        monkeypatch.setattr(tailscale, "http_health", lambda config: {"ok": False})
    saved = http_transport.load_http_config()

    result = tailscale.install(tmp_path / "photoctl", tailnet_port=8443, port=7400)
    assert result["ok"] is False and result["error"]
    assert routes == before
    assert http_transport.load_http_config() == saved


@pytest.mark.parametrize("path, handler, named", [
    ("/photoctl/", {"Path": "/Users/me/shared"}, "/Users/me/shared"),  # How Tailscale keeps a folder.
    ("/photoctl", {"Path": "/Users/me/file.txt"}, "/Users/me/file.txt"),
    ("/photoctl", {"Text": "hi"}, "something else"),
])
def test_a_route_that_shares_files_is_not_replaced(monkeypatch, path, handler, named):
    commands = []

    def run(arguments, *, timeout):
        commands.append(arguments)
        return subprocess.CompletedProcess(arguments, 0, json.dumps({"Web": {f"{HOST}:8443": {"Handlers": {path: handler}}}}), "")

    monkeypatch.setattr(tailscale, "tailscale_path", lambda: "/usr/local/bin/tailscale")
    monkeypatch.setattr(tailscale, "_run", run)
    with pytest.raises(tailscale.TailnetError, match=f"port 8443 already serves {named}"):
        tailscale.publish_path(path="/photoctl", target=OURS, port=8443)
    assert all("status" in command for command in commands)


def test_only_funnel_on_the_port_in_use_counts(endpoint, monkeypatch):
    _set_up(httpsPort=8443)
    _fake_tailnet(monkeypatch, {8443: OURS}, funnel=(443,))
    assert tailscale.overview()["active"] is True
    _fake_tailnet(monkeypatch, {8443: OURS}, funnel=(8443,))
    assert "exposes port 8443" in tailscale.state_text(tailscale.overview())


def test_an_old_route_that_cannot_be_removed_is_named(endpoint, monkeypatch, tmp_path):
    _set_up()
    routes = {443: OURS}
    _fake_tailnet(monkeypatch, routes)
    answering = tailscale._run
    monkeypatch.setattr(tailscale, "_run", lambda arguments, *, timeout: (
        None if arguments[-1] == "off" else answering(arguments, timeout=timeout)))
    result = tailscale.install(tmp_path / "photoctl", tailnet_port=8443)
    assert result["ok"] is False
    assert f"https://{HOST}:8443/photoctl" in result["error"]
    assert "tailscale serve --https=443 --set-path=/photoctl off" in result["error"]


@pytest.mark.parametrize("argv, said", [
    (["tailscale", "--https-port", "0"], "1...65535"),
    (["tailscale", "--https-port", "65536"], "1...65535"),
    (["codex", "--https-port", "8443"], "is for tailscale"),
])
def test_an_https_port_that_means_nothing_is_refused(monkeypatch, capsys, argv, said):
    monkeypatch.setattr("photoctl.mcp.installers.install_client", lambda *a, **k: pytest.fail("installed"))
    assert main(["mcp", "install", *argv, "--json"]) == 2
    assert said in capsys.readouterr().err


def test_a_folder_this_account_cannot_open_is_skipped(tmp_path, monkeypatch):
    """`mcp status` crashed on a Mac whose /usr/local/bin only root can open."""

    closed = tmp_path / "closed"
    closed.mkdir()
    working = tmp_path / "tailscale"
    working.touch()
    monkeypatch.delenv("PHOTOCTL_TAILSCALE_PATH", raising=False)
    monkeypatch.setattr(tailscale.shutil, "which", lambda name: None)
    monkeypatch.setattr(tailscale, "TAILSCALE_PATHS", (closed / "tailscale", working))
    closed.chmod(0)
    try:
        assert tailscale.tailscale_path() == working
    finally:
        closed.chmod(0o700)
