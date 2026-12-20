"""An update must not claim success while either installed service is stale."""

import pytest

from photoctl import VERSION, install_health


def test_first_install_accepts_transport_before_photos_permission(monkeypatch):
    monkeypatch.setattr(install_health, "host_status", lambda **kw: {
        "available": True, "ready": False, "permissions": {"photos": "notDetermined"}})
    install_health.wait_for_host(timeout=0)


@pytest.mark.parametrize("status,reason", [
    ({"error": "protocol mismatch"}, "protocol mismatch"),
    # The usual advice, not to reinstall, is wrong once the new version is gone.
    ({"error": "Do not reinstall.", "errorCode": "capability_host_timeout"}, "external drive.*run the installer again"),
    ({"error": "crashed", "errorCode": "capability_host_timeout", "launchAgent": {"crashLoop": True}}, "crashed"),
])
def test_host_start_failure_reaches_the_installers_rollback(monkeypatch, status, reason):
    monkeypatch.setattr(install_health, "host_status", lambda **kw: {"available": False, **status})
    with pytest.raises(RuntimeError, match=reason):
        install_health.wait_for_host(timeout=0)


@pytest.mark.parametrize("pid,version", [(8, VERSION), (9, "older")])
def test_remote_upgrade_rejects_old_process_or_old_code(monkeypatch, pid, version):
    states = iter([{"loaded": True, "pid": 8}, {"pid": pid}])
    monkeypatch.setattr(install_health, "http_agent_status", lambda: next(states))
    monkeypatch.setattr(install_health, "load_http_config", lambda: {"port": 7364})
    monkeypatch.setattr(install_health, "restart_http_agent", lambda: True)
    monkeypatch.setattr(install_health, "http_health", lambda *a, **kw: {"ok": True, "version": version})
    with pytest.raises(RuntimeError, match="installed version"):
        install_health.reload_endpoint(timeout=0)


def test_remote_upgrade_waits_for_new_process_and_current_code(monkeypatch):
    states = iter([{"loaded": True, "pid": 8}, {}, {"pid": 9}])
    monkeypatch.setattr(install_health, "http_agent_status", lambda: next(states))
    monkeypatch.setattr(install_health, "load_http_config", lambda: {"port": 7364})
    monkeypatch.setattr(install_health, "restart_http_agent", lambda: True)
    monkeypatch.setattr(install_health, "http_health", lambda *a, **kw: {"ok": True, "version": VERSION})
    monkeypatch.setattr(install_health.time, "sleep", lambda _: None)
    install_health.reload_endpoint()


def test_upgrade_does_not_enable_an_unused_endpoint(monkeypatch):
    monkeypatch.setattr(install_health, "http_agent_status", lambda: {"loaded": False})

    def forbidden():
        pytest.fail("An upgrade must not start an endpoint the user has not enabled")

    monkeypatch.setattr(install_health, "load_http_config", forbidden)
    monkeypatch.setattr(install_health, "restart_http_agent", forbidden)
    install_health.reload_endpoint()
