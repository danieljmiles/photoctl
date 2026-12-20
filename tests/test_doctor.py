"""`photoctl doctor`: every state it can report, and the fix it gives.

Doctor is the one command an agent is told to run when something is
wrong, so its verdicts and its fixes are a contract. It reads one status
dictionary from the Capability Host and decides everything from that, so
every branch is reachable by handing it a different dictionary. No test
here touches the live host.
"""

from __future__ import annotations

import json
import re

import pytest

from photoctl import PROTOCOL_VERSION, VERSION
from photoctl.broker import HOST_TIMEOUT_CODE, CapabilityHostError, HostTimeout
from photoctl.doctor import build, capabilities, run_capabilities, run_doctor


def healthy() -> dict:
    """The status a correctly installed, authorized host returns."""
    return {
        "available": True,
        "installed": True,
        "ready": True,
        "fullReady": True,
        "protocolVersion": PROTOCOL_VERSION,
        "scope": "photos-read",
        "permissions": {"photos": "authorized"},
        "library": {
            "opened": True,
            "authorization": "authorized",
            "limited": False,
            "accessLevel": "read",
            "cloudIdentifierAvailable": True,
        },
        "app": {"path": "/x", "bundleIdentifier": "net.macstories.photoctl.capability-host"},
        "launchAgent": {"loaded": True, "state": "running", "pid": 501, "runs": 1},
        "socket": {"secure": True},
    }


def usable_index() -> dict:
    """An id index the Capability Host can decode: two ids already handed out."""
    return {
        "nextId": 3,
        "byLocalIdentifier": {"asset/a": 1, "asset/b": 2},
        "byNumericId": {"1": "asset/a", "2": "asset/b"},
        "cloudToLocal": {},
        "generation": 1,
    }


def write_index(support, record: dict | str | bytes | None = None):
    """Put an index on disk. A str or bytes lands verbatim, damage and all."""
    path = support / "id-index.json"
    if record is None:
        record = usable_index()
    if isinstance(record, bytes):
        path.write_bytes(record)
    elif isinstance(record, str):
        path.write_text(record, encoding="utf-8")
    else:
        path.write_text(json.dumps(record), encoding="utf-8")
    return path


@pytest.fixture(autouse=True)
def quiet_mcp(monkeypatch):
    """Doctor's MCP probe reads client configs; the states here are ours."""
    monkeypatch.setattr(
        "photoctl.doctor._mcp_status",
        lambda: {"ok": True, "clients": [], "tailscale": {}},
    )


@pytest.fixture
def report(monkeypatch, isolated_support_dir):
    """Build a doctor report from a status dictionary of the test's choosing."""

    def make(host=None, **kwargs):
        monkeypatch.setattr("photoctl.doctor.host_status", lambda: host or healthy())
        return build(**kwargs)

    return make


def check(payload, name):
    return next(item for item in payload["checks"] if item["name"] == name)


def names(payload, status):
    return [item["name"] for item in payload["checks"] if item["status"] == status]


# --- the healthy case -----------------------------------------------------


def test_a_healthy_install_reports_ok(report):
    payload = report()
    assert payload["ok"] is True
    assert payload["failures"] == 0
    assert payload["version"] == VERSION
    assert payload["access"]["effective"] == {"route": "capabilityHost", "ready": True}


def test_the_library_block_repeats_what_the_host_said(report):
    library = report()["library"]
    assert library["authorization"] == "authorized"
    assert library["limited"] is False
    assert library["cloudIdentifierAvailable"] is True
    assert library["opened"] is True


# --- the host is not there ------------------------------------------------


def test_a_missing_host_tells_you_to_install_it(report, monkeypatch):
    monkeypatch.setenv("PHOTOCTL_APP_DIR", "/nonexistent")
    payload = report({"available": False, "installed": False, "error": "no socket"})
    assert payload["ok"] is False
    assert check(payload, "capability_host_installed")["status"] == "fail"
    assert "install.sh" in check(payload, "capability_host_installed")["fix"]
    assert payload["access"]["effective"]["route"] == "unavailable"


def test_an_installed_host_that_is_silent_tells_you_to_restart_it(report):
    payload = report({"available": False, "installed": True, "error": "connection refused"})
    socket = check(payload, "capability_host_socket")
    assert socket["status"] == "fail"
    assert "restart-host" in socket["fix"]
    assert "install.sh" not in socket["fix"]
    # A silent host is not a Photos problem, and not a reason to reinstall.
    photos = check(payload, "photos_authorization")
    assert photos["status"] == "fail"
    assert "host not answering" in photos["detail"]
    assert "restart-host" in photos["fix"]
    assert "Grant Photos access" not in photos["fix"]
    protocol = check(payload, "capability_host_protocol")
    assert protocol["status"] == "warn"
    assert "not checked" in protocol["detail"]
    assert "fix" not in protocol


def test_a_busy_host_is_never_a_reason_to_reinstall(report):
    """Re-signing the app resets the Photos grant. A timeout is not that."""
    payload = report(
        {"available": False, "installed": True, "errorCode": HOST_TIMEOUT_CODE, "error": "host timed out"}
    )
    socket = check(payload, "capability_host_socket")
    assert socket["status"] == "fail"
    assert "Do not reinstall" in socket["fix"]
    assert check(payload, "photos_authorization")["status"] == "warn"
    assert "not checked" in check(payload, "photos_authorization")["detail"]
    assert "timed out" in check(payload, "photos_authorization")["detail"]
    assert "Grant Photos" not in check(payload, "photos_authorization")["fix"]
    assert check(payload, "capability_host_protocol")["status"] == "warn"


def test_a_timeout_mentions_a_library_photos_cannot_open(report):
    """With the library's drive unplugged, PhotoKit never answers. Retrying and
    restarting, the only advice given, never helped."""
    payload = report({"available": False, "installed": True, "errorCode": HOST_TIMEOUT_CODE})
    assert "external drive" in check(payload, "capability_host_socket")["fix"]
    assert "external drive" in str(HostTimeout())


def test_a_protocol_mismatch_is_the_one_case_that_wants_a_reinstall(report):
    host = healthy() | {"protocolVersion": PROTOCOL_VERSION + 1}
    payload = report(host)
    protocol = check(payload, "capability_host_protocol")
    assert protocol["status"] == "fail"
    assert "Reinstall" in protocol["fix"]


# --- Photos authorization -------------------------------------------------


def test_a_limited_library_is_a_warning_not_a_failure(report):
    host = healthy()
    host["permissions"]["photos"] = "limited"
    host["library"]["limited"] = True
    payload = report(host)
    assert check(payload, "photos_authorization")["status"] == "warn"
    assert "limited library" in check(payload, "photos_authorization")["detail"]
    assert payload["library"]["limited"] is True


@pytest.mark.parametrize("state", ["denied", "restricted", "unknown"])
def test_a_refused_grant_points_at_system_settings(report, state):
    host = healthy()
    host["permissions"]["photos"] = state
    payload = report(host)
    authorization = check(payload, "photos_authorization")
    assert authorization["status"] == "fail"
    assert "System Settings" in authorization["fix"]


def test_an_ungranted_library_points_at_onboard(report):
    host = healthy()
    host["permissions"]["photos"] = "notDetermined"
    fix = check(report(host), "photos_authorization")["fix"]
    assert "onboard" in fix


def test_an_unknown_permission_string_is_not_trusted(report):
    host = healthy()
    host["permissions"]["photos"] = "banana"
    host["library"]["authorization"] = "authorized"
    assert check(report(host), "photos_authorization")["detail"].startswith("authorized")


def test_the_library_falls_back_when_permissions_are_absent(report):
    host = healthy()
    del host["permissions"]
    assert report(host)["library"]["authorization"] == "authorized"


def test_a_host_that_cannot_open_the_library_fails(report):
    host = healthy()
    host["library"]["opened"] = False
    host["library"]["probeError"] = "fetch raised"
    payload = report(host)
    library = check(payload, "photos_library")
    assert library["status"] == "fail"
    assert library["detail"] == "fetch raised"
    assert payload["access"]["effective"]["ready"] is False


def test_a_host_that_omits_the_library_probe_is_a_warning(report):
    host = healthy()
    del host["library"]["opened"]
    assert check(report(host), "photos_library")["status"] == "warn"


# --- launchd --------------------------------------------------------------


def test_a_paused_host_names_the_signal_and_the_pid(report):
    host = healthy()
    host["launchAgent"] = {"loaded": True, "stopped": True, "pid": 77}
    launchd = check(report(host), "capability_host_launchd")
    assert launchd["status"] == "fail"
    assert "77" in launchd["detail"]
    assert "SIGCONT" in launchd["fix"]


def test_a_crash_looping_host_is_a_failure(report):
    host = healthy()
    host["launchAgent"] = {
        "loaded": True,
        "crashLoop": True,
        "runs": 12,
        "lastTerminatingSignalName": "SIGSEGV",
    }
    launchd = check(report(host), "capability_host_launchd")
    assert launchd["status"] == "fail"
    assert "SIGSEGV" in launchd["detail"]


def test_a_host_that_already_restarted_itself_is_only_a_warning(report):
    host = healthy()
    host["launchAgent"] = {
        "loaded": True,
        "state": "running",
        "recentCrash": True,
        "pid": 9,
        "runs": 3,
        "lastTerminatingSignalName": "SIGABRT",
    }
    launchd = check(report(host), "capability_host_launchd")
    assert launchd["status"] == "warn"
    assert "SIGABRT" in launchd["detail"]
    assert "KeepAlive already restarted" in launchd["fix"]


def test_an_unloaded_agent_on_an_installed_host_is_a_warning(report):
    host = healthy()
    host["launchAgent"] = {"loaded": False}
    launchd = check(report(host), "capability_host_launchd")
    assert launchd["status"] == "warn"
    assert "restart-host" in launchd["fix"]


def test_a_running_agent_reports_its_pid(report):
    assert "pid=501" in check(report(), "capability_host_launchd")["detail"]


# --- the id index ---------------------------------------------------------


def test_a_new_install_has_no_id_index_yet(report):
    """It warned about deleting a file that had never been there."""
    index = check(report(), "id_index")
    assert index["status"] == "ok"
    assert "fix" not in index


def test_a_missing_id_index_warns_that_ids_will_move(report, isolated_support_dir):
    # The host writes this file next to the index, so here the index was deleted.
    (isolated_support_dir / "id-index.generation").write_text("1", encoding="utf-8")
    index = check(report(), "id_index")
    assert index["status"] == "warn"
    assert "rematerialize" in index["detail"]


def test_a_first_generation_index_is_ok(report, isolated_support_dir):
    write_index(isolated_support_dir)
    (isolated_support_dir / "id-index.generation").write_text("1", encoding="utf-8")
    assert check(report(), "id_index")["status"] == "ok"


def test_a_recreated_index_warns_that_numeric_ids_moved(report, isolated_support_dir):
    write_index(isolated_support_dir)
    (isolated_support_dir / "id-index.generation").write_text("4", encoding="utf-8")
    index = check(report(), "id_index")
    assert index["status"] == "warn"
    assert "generation 4" in index["detail"]
    assert "remapped" in index["fix"]


def test_an_unreadable_generation_is_not_fatal(report, isolated_support_dir):
    write_index(isolated_support_dir)
    (isolated_support_dir / "id-index.generation").write_text("not a number", encoding="utf-8")
    assert check(report(), "id_index")["status"] == "ok"


def test_a_truncated_id_index_fails_and_names_the_file(report, isolated_support_dir):
    """The failure the docs send people to doctor for, and the one it missed.

    A half-written index makes every hosted read fail. Doctor used to call
    that same index ok, because it only checked that the file existed.
    """
    whole = json.dumps(usable_index())
    path = write_index(isolated_support_dir, whole[: len(whole) // 2])
    payload = report()
    index = check(payload, "id_index")
    assert index["status"] == "fail"
    assert str(path) in index["detail"]
    assert "is not valid JSON" in index["detail"]
    assert "rebuild" in index["fix"]
    assert payload["ok"] is False
    assert payload["capabilityHost"]["idIndex"]["readable"] is False


def test_a_hostile_next_id_fails_before_it_can_reach_the_host(report, isolated_support_dir):
    """`nextId` at Int.max killed the host process, and launchd restarted it
    into the same crash. Doctor names it instead."""
    write_index(isolated_support_dir, usable_index() | {"nextId": 2**63 - 1})
    index = check(report(), "id_index")
    assert index["status"] == "fail"
    assert "nextId" in index["detail"]


def test_a_next_id_below_one_fails(report, isolated_support_dir):
    write_index(isolated_support_dir, usable_index() | {"nextId": 0})
    assert check(report(), "id_index")["status"] == "fail"


def test_an_empty_object_is_not_a_usable_index(report, isolated_support_dir):
    write_index(isolated_support_dir, {})
    index = check(report(), "id_index")
    assert index["status"] == "fail"
    assert "missing" in index["detail"]


def test_an_index_with_the_wrong_value_types_fails(report, isolated_support_dir):
    write_index(isolated_support_dir, usable_index() | {"byNumericId": {"1": 7}})
    index = check(report(), "id_index")
    assert index["status"] == "fail"
    assert "byNumericId" in index["detail"]


@pytest.mark.parametrize(
    ("damage", "named"),
    [
        ({"cloudToLocal": {"cloud/a": 1}}, "cloudToLocal"),
        ({"cloudToLocal": ["asset/a"]}, "cloudToLocal"),
        ({"generation": "2"}, "generation"),
        ({"generation": 1.5}, "generation"),
    ],
)
def test_a_damaged_optional_key_fails_the_way_the_host_does(report, isolated_support_dir, damage, named):
    """The host decodes `cloudToLocal` and `generation` whenever they are
    present, so a wrong type there fails every hosted read. Doctor checked
    only the required keys and called that index ok."""
    write_index(isolated_support_dir, usable_index() | damage)
    index = check(report(), "id_index")
    assert index["status"] == "fail"
    assert named in index["detail"]


def test_absent_or_null_optional_keys_are_fine(report, isolated_support_dir):
    record = usable_index()
    del record["cloudToLocal"]
    record["generation"] = None
    write_index(isolated_support_dir, record)
    assert check(report(), "id_index")["status"] == "ok"


def test_a_null_required_key_still_fails(report, isolated_support_dir):
    write_index(isolated_support_dir, usable_index() | {"byLocalIdentifier": None})
    index = check(report(), "id_index")
    assert index["status"] == "fail"
    assert "byLocalIdentifier" in index["detail"]


def test_a_damaged_index_makes_doctor_exit_nonzero(monkeypatch, isolated_support_dir, capsys):
    monkeypatch.setattr("photoctl.doctor.host_status", lambda: healthy())
    write_index(isolated_support_dir, b'{"nextId": 1, "byLocal')
    assert run_doctor(json_mode=True, for_agent=True) == 1
    payload = json.loads(capsys.readouterr().out)
    assert payload["ok"] is False
    assert payload["agent_note"].startswith("id_index:")


# --- what doctor promises across every state ------------------------------


SCENARIOS = {
    "healthy": healthy(),
    "absent": {"available": False, "installed": False},
    "silent": {"available": False, "installed": True},
    "timed_out": {"available": False, "installed": True, "errorCode": HOST_TIMEOUT_CODE},
    "denied": healthy() | {"permissions": {"photos": "denied"}},
    "mismatched": healthy() | {"protocolVersion": 99},
}


@pytest.mark.parametrize("host", SCENARIOS.values(), ids=list(SCENARIOS))
def test_every_failure_carries_a_fix(report, host):
    """A failure an agent cannot act on is worse than no check at all."""
    for item in report(host)["checks"]:
        if item["status"] == "fail":
            assert item.get("fix"), item["name"]


@pytest.mark.parametrize("host", SCENARIOS.values(), ids=list(SCENARIOS))
def test_no_fix_ever_suggests_granting_photos_to_the_caller(report, host):
    """The whole design rests on Terminal and Python never holding the grant."""
    for item in report(host)["checks"]:
        fix = item.get("fix") or ""
        for told in re.finditer(r"(not )?grant Photos(?: access)? to ([^.]*)", fix, re.IGNORECASE):
            assert told.group(1) or told.group(2).startswith("PhotoCTL Capability Host"), fix


@pytest.mark.parametrize("host", SCENARIOS.values(), ids=list(SCENARIOS))
def test_the_report_always_has_the_shape_agents_read(report, host):
    payload = report(host)
    assert {"ok", "access", "capabilityHost", "library", "commandScope", "checks"} <= set(payload)
    assert payload["capabilityHost"]["expectedProtocolVersion"] == PROTOCOL_VERSION
    assert payload["failures"] == len(names(payload, "fail"))
    assert payload["warnings"] == len(names(payload, "warn"))
    assert payload["ok"] is (payload["failures"] == 0)


# --- the agent note -------------------------------------------------------


@pytest.mark.parametrize("host", SCENARIOS.values(), ids=list(SCENARIOS))
def test_the_agent_note_never_sends_an_agent_back_to_doctor(report, host):
    """An agent told to rerun doctor loops forever instead of fixing it."""
    note = report(host, for_agent=True)["agent_note"]
    assert "doctor" not in note
    assert "checks[].fix" in note or "access.effective" in note


def test_the_agent_note_leads_with_the_first_failure(report):
    note = report({"available": False, "installed": False}, for_agent=True)["agent_note"]
    assert note.startswith("capability_host_installed:")


def test_the_agent_note_counts_the_rest(report):
    note = report({"available": False, "installed": False}, for_agent=True)["agent_note"]
    assert "more fail(s)" in note


def test_a_clean_report_points_at_effective_access(report):
    assert "access.effective" in report(for_agent=True)["agent_note"]


def test_a_note_is_only_built_for_agents(report):
    assert "agent_note" not in report()


# --- capabilities ---------------------------------------------------------


def test_capabilities_never_claims_a_write(monkeypatch):
    monkeypatch.setattr("photoctl.doctor.host_status", lambda: healthy())
    payload = capabilities()
    assert payload["writes"] is False
    assert payload["accessLevel"] == "read"
    assert payload["protocolVersion"] == PROTOCOL_VERSION


def test_capabilities_gates_every_feature_on_the_grant(monkeypatch):
    host = healthy()
    host["permissions"]["photos"] = "denied"
    monkeypatch.setattr("photoctl.doctor.host_status", lambda: host)
    features = capabilities()["features"]
    for name in ("libraryRead", "resourceInspection", "locationMetadata"):
        assert features[name]["available"] is False
        assert features[name]["reason"]


def test_capabilities_survives_a_host_that_is_not_there(monkeypatch):
    def boom():
        raise CapabilityHostError("not running", code="host_unavailable")

    monkeypatch.setattr("photoctl.doctor.host_status", boom)
    payload = capabilities()
    assert payload["features"]["libraryRead"]["available"] is False
    assert payload["features"]["capabilityHost"]["available"] is False


# --- the printed output ---------------------------------------------------


def test_doctor_json_is_the_whole_report(monkeypatch, capsys):
    monkeypatch.setattr("photoctl.doctor.host_status", lambda: healthy())
    assert run_doctor(json_mode=True, for_agent=False) == 0
    assert json.loads(capsys.readouterr().out)["ok"] is True


def test_doctor_exits_nonzero_when_something_failed(monkeypatch, capsys):
    monkeypatch.setattr("photoctl.doctor.host_status", lambda: {"available": False})
    assert run_doctor(json_mode=True, for_agent=False) == 1
    capsys.readouterr()


def test_the_human_report_prints_a_fix_only_where_one_is_needed(monkeypatch, capsys):
    monkeypatch.setattr("photoctl.doctor.host_status", lambda: {"available": False})
    run_doctor(json_mode=False, for_agent=False)
    out = capsys.readouterr().out
    assert "PhotoCTL doctor" in out
    assert "[fail]" in out
    assert "fix:" in out


def test_the_agent_report_ends_with_its_note(monkeypatch, capsys):
    monkeypatch.setattr("photoctl.doctor.host_status", lambda: healthy())
    run_doctor(json_mode=False, for_agent=True)
    assert "never grant Photos" in capsys.readouterr().out


def test_capabilities_tells_a_person_what_is_missing_and_why(monkeypatch, capsys):
    monkeypatch.setattr("photoctl.doctor.host_status", lambda: healthy())
    assert run_capabilities(json_mode=False) == 0
    lines = capsys.readouterr().out.splitlines()
    assert lines[0].endswith("Library writes: never")
    assert any(line.startswith("  yes  libraryRead") for line in lines)
    people = next(line for line in lines if "people" in line)
    assert people.startswith("  no ") and people.endswith("*")
    assert lines[-1].startswith("* Public PhotoKit does not publish this.")


def test_capabilities_json_is_the_payload(monkeypatch, capsys):
    monkeypatch.setattr("photoctl.doctor.host_status", lambda: healthy())
    run_capabilities(json_mode=True)
    assert json.loads(capsys.readouterr().out)["writes"] is False
