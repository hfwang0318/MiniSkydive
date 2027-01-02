"""Behavioural tests for windows/brain_health.py (loopback /health polling)."""
from __future__ import annotations

import importlib.util
import socket
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

import pytest

REPO_ROOT = Path(__file__).resolve().parent.parent


def _load_module():
    spec = importlib.util.spec_from_file_location(
        "brain_health", REPO_ROOT / "windows" / "brain_health.py"
    )
    module = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = module
    spec.loader.exec_module(module)
    return module


bh = _load_module()


def _free_port() -> int:
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


class _Handler(BaseHTTPRequestHandler):
    payload = b'{"state": "idle", "active_sessions": 0}'
    status = 200

    def do_GET(self):  # noqa: N802 - stdlib naming
        if self.path != "/health":
            self.send_error(404)
            return
        body = type(self).payload
        self.send_response(type(self).status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):  # keep pytest output quiet
        pass


def _serve(handler):
    server = ThreadingHTTPServer(("127.0.0.1", 0), handler)
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    return server


@pytest.fixture()
def healthy_server():
    server = _serve(_Handler)
    try:
        yield server.server_address[1]
    finally:
        server.shutdown()
        server.server_close()


def test_healthy_brain_is_detected(healthy_server):
    assert bh.check_health(healthy_server) is True
    assert bh.main(["--port", str(healthy_server)]) == 0


def test_unrelated_service_on_port_is_not_a_brain():
    class Foreign(_Handler):
        payload = b'{"hello": "world"}'

    server = _serve(Foreign)
    try:
        assert bh.check_health(server.server_address[1]) is False
    finally:
        server.shutdown()
        server.server_close()


def test_http_500_is_not_ready():
    class Broken(_Handler):
        status = 500

    server = _serve(Broken)
    try:
        assert bh.check_health(server.server_address[1]) is False
    finally:
        server.shutdown()
        server.server_close()


def test_closed_port_fails_fast():
    port = _free_port()
    start = time.monotonic()
    assert bh.check_health(port) is False
    assert bh.main(["--port", str(port)]) == 1
    assert time.monotonic() - start < 5


def test_wait_returns_once_brain_appears():
    port = _free_port()
    server_holder = {}

    def start_later():
        time.sleep(0.6)
        server_holder["server"] = _serve_at(port)

    def _serve_at(p):
        server = ThreadingHTTPServer(("127.0.0.1", p), _Handler)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        return server

    thread = threading.Thread(target=start_later, daemon=True)
    thread.start()
    try:
        start = time.monotonic()
        assert bh.wait_for_brain(port, wait=10) is True
        assert time.monotonic() - start < 10
    finally:
        thread.join(timeout=5)
        if "server" in server_holder:
            server_holder["server"].shutdown()
            server_holder["server"].server_close()


def test_wait_times_out_when_nothing_listens():
    port = _free_port()
    start = time.monotonic()
    assert bh.wait_for_brain(port, wait=0.5) is False
    assert 0.4 <= time.monotonic() - start < 5


def test_proxy_environment_does_not_break_loopback_check(healthy_server, monkeypatch):
    # Clash-style proxy env must not intercept the 127.0.0.1 health probe.
    monkeypatch.setenv("HTTP_PROXY", "http://127.0.0.1:9")
    monkeypatch.setenv("HTTPS_PROXY", "http://127.0.0.1:9")
    monkeypatch.setenv("NO_PROXY", "localhost,127.0.0.1,[::1]")
    assert bh.check_health(healthy_server) is True


@pytest.mark.parametrize("body", [b"", b'<html>"state"</html>', b'{"state":"idle"}',
                                  b'{"state":0,"active_sessions":1}', b'{"state":"ok","active_sessions":"0"}'])
def test_rejects_unrelated_ok_response(body):
    class Foreign(_Handler):
        payload = body

    server = _serve(Foreign)
    try:
        assert not bh.check_health(server.server_port)
    finally:
        server.shutdown()
        server.server_close()


def test_does_not_follow_redirect(healthy_server):
    class Redirect(_Handler):
        def do_GET(self):
            self.send_response(302)
            self.send_header("Location", f"http://127.0.0.1:{healthy_server}/health")
            self.end_headers()

    server = _serve(Redirect)
    try:
        assert not bh.check_health(server.server_port)
    finally:
        server.shutdown()
        server.server_close()


@pytest.mark.parametrize("port", [-1, 0, 65536])
def test_invalid_port(port):
    assert not bh.check_health(port)
    assert not bh.wait_for_brain(port)
    assert bh.main(["--port", str(port), "--spawn"]) == 2


@pytest.mark.parametrize("wait", ["-1", "nan", "inf", "-inf"])
def test_invalid_wait(wait):
    assert bh.main([f"--wait={wait}", "--spawn"]) == 2


@pytest.mark.parametrize("exit_code", [1, None])
def test_spawn_failure_cleanup_and_log_tail(tmp_path, monkeypatch, capsys, exit_code):
    from unittest.mock import Mock

    log = tmp_path / "brain.log"
    log.write_text("old data", encoding="utf-8")
    child = Mock()
    child.poll.return_value = exit_code

    def launch(cmd, **kwargs):
        assert cmd == [sys.executable, "-m", "skydive_agent.cli", "serve", "--config", "test.toml",
                       "--target", "windows", "--live", "--host", "127.0.0.1", "--port", "8790"]
        assert kwargs["env"]["PYTHONIOENCODING"] == "utf-8"
        assert log.read_bytes() == b""
        kwargs["stdout"].writelines(f"启动 {i}\n" for i in range(30))
        return child

    monkeypatch.setattr(bh.subprocess, "Popen", launch)
    probe = Mock(return_value=None)
    monkeypatch.setattr(bh, "_read_health", probe)
    # The separate post-exit check finds no other running brain.
    monkeypatch.setattr(bh, "check_health", Mock(return_value=False))
    wait = "90" if exit_code else "0.01"
    assert bh.main(["--spawn", "--log", str(log), "--config", "test.toml", "--wait", wait]) == 1
    assert capsys.readouterr().err.splitlines() == [f"启动 {i}" for i in range(5, 30)]
    if exit_code:
        probe.assert_not_called()
        child.terminate.assert_not_called()
    else:
        assert probe.call_args.kwargs["timeout"] == 0.05
        child.terminate.assert_called_once()
        child.wait.assert_called_once()


@pytest.mark.parametrize("healthy", [False, True])
def test_reconnect_checks_loopback_before_restoring_secrets(monkeypatch, healthy):
    from unittest.mock import Mock
    from windows import miniskydive_win as win

    client = win.MiniSkydiveWindowsClient.__new__(win.MiniSkydiveWindowsClient)
    client.ws_url = "ws://127.0.0.1:8888/v1/session"
    monkeypatch.setattr(win, "_load_saved_win_settings", lambda: {"token": "example", "asr_api_key": "example"})
    probe = Mock(return_value=healthy)
    monkeypatch.setattr(win.brain_health, "check_health", probe)
    opener = Mock()
    monkeypatch.setattr(win, "_NO_PROXY_OPENER", opener)
    client._hydrate_saved_settings_to_backend()
    probe.assert_called_once_with(8888)
    if healthy:
        assert opener.open.call_args.args[0].full_url == "http://127.0.0.1:8888/v1/config"
    else:
        opener.open.assert_not_called()


@pytest.mark.parametrize("pid,exited,expected", [(222, False, 3), (222, True, 3), (111, False, 0), (None, False, 0)])
def test_spawn_checks_ownership_before_claiming_backend(tmp_path, monkeypatch, pid, exited, expected):
    import json
    from unittest.mock import Mock

    class Brain(_Handler):
        payload = json.dumps({"state": "idle", "active_sessions": 0, "pid": pid}).encode() if pid else _Handler.payload

    child = Mock(pid=111)
    child.poll.return_value = 1 if exited else None
    monkeypatch.setattr(bh.subprocess, "Popen", Mock(return_value=child))
    server = _serve(Brain)
    try:
        assert bh.main(["--spawn", "--log", str(tmp_path / "brain.log"),
                        "--port", str(server.server_port), "--wait", "1"]) == expected
    finally:
        server.shutdown()
        server.server_close()
    if expected == 3 and not exited:
        child.terminate.assert_called_once()
        child.wait.assert_called_once()
    else:
        child.terminate.assert_not_called()
