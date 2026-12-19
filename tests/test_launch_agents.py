from __future__ import annotations

from photoctl.launch_agents import _apply_print


def test_crash_flags_fire_while_running(monkeypatch):
    monkeypatch.setattr("photoctl.launch_agents._process_stopped", lambda pid: False)
    text = """
	state = running
	pid = 1234
	runs = 3
	last terminating signal = 6
"""
    payload = _apply_print({}, text)
    assert payload["state"] == "running"
    assert payload["recentCrash"] is True
    assert payload["crashLoop"] is False
    assert payload["lastTerminatingSignalName"] == "SIGABRT"


def test_crash_loop_fires_while_running(monkeypatch):
    monkeypatch.setattr("photoctl.launch_agents._process_stopped", lambda pid: False)
    text = """
	state = running
	pid = 99
	runs = 5
	last terminating signal = SIGABRT: 6
"""
    payload = _apply_print({}, text)
    assert payload["state"] == "running"
    assert payload["recentCrash"] is True
    assert payload["crashLoop"] is True


def test_sigkill_is_not_a_crash_class(monkeypatch):
    monkeypatch.setattr("photoctl.launch_agents._process_stopped", lambda pid: False)
    text = """
	state = running
	pid = 8
	runs = 12
	last terminating signal = SIGKILL: 9
"""
    payload = _apply_print({}, text)
    assert payload["recentCrash"] is False
    assert payload["crashLoop"] is False
    assert payload["lastTerminatingSignalName"] == "SIGKILL"


def _payload_for(signal_line: str, *, runs: int = 6) -> dict:
    text = f"""
	state = running
	pid = 42
	runs = {runs}
	last terminating signal = {signal_line}
"""
    return _apply_print({}, text)


def test_a_swift_trap_is_a_crash(monkeypatch):
    # launchctl prints Darwin's own wording. A failed `try!` or a nil
    # force-unwrap on Apple silicon ends in SIGTRAP, and a host looping on
    # one was reported as healthy.
    monkeypatch.setattr("photoctl.launch_agents._process_stopped", lambda pid: False)
    payload = _payload_for("Trace/BPT trap: 5")
    assert payload["lastTerminatingSignalName"] == "SIGTRAP"
    assert payload["recentCrash"] is True
    assert payload["crashLoop"] is True


def test_every_crash_signal_is_named_by_its_darwin_number(monkeypatch):
    monkeypatch.setattr("photoctl.launch_agents._process_stopped", lambda pid: False)
    for line, name in [
        ("Illegal instruction: 4", "SIGILL"),
        ("Abort trap: 6", "SIGABRT"),
        ("Floating point exception: 8", "SIGFPE"),
        ("Bus error: 10", "SIGBUS"),
        ("Segmentation fault: 11", "SIGSEGV"),
        ("Bad system call: 12", "SIGSYS"),
        ("Broken pipe: 13", "SIGPIPE"),
    ]:
        payload = _payload_for(line, runs=1)
        assert payload["lastTerminatingSignalName"] == name, line
        assert payload["recentCrash"] is True, line
        assert payload["crashLoop"] is False, line


def test_signal_nineteen_is_sigcont_on_darwin(monkeypatch):
    monkeypatch.setattr("photoctl.launch_agents._process_stopped", lambda pid: False)
    payload = _payload_for("Continued: 19")
    assert payload["lastTerminatingSignalName"] == "SIGCONT"
    assert payload["recentCrash"] is False


def test_a_plain_termination_is_not_a_crash(monkeypatch):
    # The exact line launchctl printed for a real agent on this Mac.
    monkeypatch.setattr("photoctl.launch_agents._process_stopped", lambda pid: False)
    payload = _payload_for("Terminated: 15")
    assert payload["lastTerminatingSignalName"] == "SIGTERM"
    assert payload["recentCrash"] is False


def test_the_wording_alone_still_names_a_trap(monkeypatch):
    monkeypatch.setattr("photoctl.launch_agents._process_stopped", lambda pid: False)
    payload = _payload_for("Trace/BPT trap")
    assert payload["lastTerminatingSignalName"] == "SIGTRAP"
    assert payload["recentCrash"] is True
