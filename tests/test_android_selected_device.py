"""Selected-device readiness in Android diagnostics (issue #129)."""

from unittest.mock import Mock

import pytest
from starlette.testclient import TestClient

from skydive_agent.actions import android_executor as android
from skydive_agent.actions.executor import check_platform_permissions
from skydive_agent.agent.runtime import SkyDiveRuntime
from skydive_agent.api.server import create_app
from skydive_agent.audio.asr import MockASR
from skydive_agent.config import AppConfig, VADConfig
from skydive_agent.context.history_store import HistoryStore


@pytest.fixture
def adb(monkeypatch):
    devices = [
        {"serial": "A", "state": "offline", "detail": ""},
        {"serial": "B", "state": "device", "detail": ""},
    ]
    size = Mock(return_value=(1080, 2400))
    monkeypatch.delenv("ANDROID_SERIAL", raising=False)
    monkeypatch.setattr(android, "resolve_adb_binary", lambda *_: "adb")
    monkeypatch.setattr(android, "list_android_devices", lambda *_: devices)
    monkeypatch.setattr(android, "_DEVICE_DIMENSIONS", {})
    monkeypatch.setattr(android, "query_android_display_size", size)
    return devices, size


@pytest.mark.parametrize("state", ["offline", "unauthorized", "absent"])
def test_selected_device_must_be_online_even_when_another_is_ready(adb, state):
    devices, size = adb
    if state == "absent":
        devices.pop(0)
    else:
        devices[0]["state"] = state

    result = check_platform_permissions(target="android", adb_serial="A")

    assert result["serial"] == "A"
    assert result["screen_recording"] is result["accessibility"] is False
    assert result["logical_width"] is result["logical_height"] is None
    size.assert_not_called()


@pytest.mark.parametrize(
    ("requested", "env", "selected"),
    [("", "", "A"), ("", " B ", "B"), (" A ", "B", "A")],
)
def test_ready_target_matches_execution_selection(adb, monkeypatch, requested, env, selected):
    devices, size = adb
    devices[0]["state"] = "device"
    monkeypatch.setenv("ANDROID_SERIAL", env)

    result = android.check_android_permissions(requested)

    assert result["serial"] == android.pick_android_serial(requested) == selected
    assert result["screen_recording"] is result["accessibility"] is True
    assert (result["logical_width"], result["logical_height"]) == (1080, 2400)
    size.assert_called_once_with(selected, "adb")


def test_auto_selection_skips_offline_devices_and_reuses_ready_dimensions(adb):
    devices, size = adb
    android._DEVICE_DIMENSIONS["B"] = (720, 1600)
    result = android.check_android_permissions()
    assert result["serial"] == "B"
    assert result["screen_recording"] is result["accessibility"] is True
    assert (result["logical_width"], result["logical_height"]) == (720, 1600)

    devices.pop()
    result = android.check_android_permissions()
    assert result["serial"] is None
    assert result["screen_recording"] is result["accessibility"] is False
    assert result["logical_width"] is result["logical_height"] is None
    size.assert_not_called()


@pytest.fixture
def device_scan(adb, monkeypatch):
    scan = Mock(return_value=adb[0])
    monkeypatch.setattr("skydive_agent.api.server.list_android_devices", scan)
    monkeypatch.setattr(android, "list_android_devices", scan)
    return scan


def device_client(tmp_path, target, serial=""):
    cfg = AppConfig(vad=VADConfig(backend="energy"))
    cfg.agent.device_target = target
    cfg.agent.adb_serial = serial
    cfg.context.runs_dir = str(tmp_path)
    cfg.context.persistent_desktop_memory = False
    cfg.context.restore_recent_memory = False
    history = HistoryStore(tmp_path, session_id="phone")
    runtime = SkyDiveRuntime(cfg, llm=object(), asr=MockASR(), history=history)
    return TestClient(create_app(runtime=runtime))


@pytest.mark.parametrize(("serial", "env"), [("A", ""), ("", "A")])
def test_device_api_ignores_stale_dimensions_for_offline_target(adb, device_scan, monkeypatch, tmp_path, serial, env):
    devices, size = adb
    monkeypatch.setenv("ANDROID_SERIAL", env)
    android._DEVICE_DIMENSIONS["A"] = (720, 1600)
    with device_client(tmp_path, "android", serial) as client:
        response = client.get("/v1/device")

    assert response.status_code == 200
    perms = response.json()["permissions"]
    device_scan.assert_called_once()
    assert response.json()["adb_devices"] == perms["devices"] == devices
    assert perms["serial"] == "A"
    assert perms["screen_recording"] is perms["accessibility"] is False
    assert perms["logical_width"] is perms["logical_height"] is None
    size.assert_not_called()


def test_device_api_scans_on_demand_on_desktop_and_once_on_switch(adb, device_scan, monkeypatch, tmp_path):
    devices, _ = adb
    monkeypatch.setattr("skydive_agent.actions.windows_executor.check_windows_permissions", lambda: {})

    with device_client(tmp_path, "windows") as client:
        assert client.get("/v1/device").json()["adb_devices"] == []
        device_scan.assert_not_called()
        assert client.get("/v1/device?scan_adb=1").json()["adb_devices"] == devices
        device_scan.assert_called_once()
        device_scan.reset_mock()
        result = client.post("/v1/device", json={"device_target": "phone"}).json()
        device_scan.assert_called_once()
        assert result["adb_devices"] == result["permissions"]["devices"] == devices
