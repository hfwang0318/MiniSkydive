import json

from skydive_agent.context.history_store import HistoryStore
from skydive_agent.types import ActionCommand, ActionResult


def test_redact_credentials_in_both_history_formats_without_mutating_actions(tmp_path):
    history = HistoryStore(tmp_path, session_id="redaction")
    fake = "sk-" + "example" * 4
    command = ActionCommand("type", {"text": fake}, f'type "{fake}"')
    result = ActionResult(command, ok=False, error="token=demo_error")
    history.log_user_input('password="demo phrase" and 密码：虚构口令', source="voice")
    history.log_actions(1, command.raw, [result])
    history.log_bash(
        "demo --api-key demo_argument", exit_code=1, elapsed_ms=1,
        stdout='SERVICE_API_KEY=demo_env\n{"access_token": "demo_json"}',
        stderr="Authorization: Bearer demo_header",
    )
    history.log_user_input("open password settings and inspect token counts", source="text")
    events = history.events_path.read_text(encoding="utf-8")
    for text in (history.history_path.read_text(encoding="utf-8"), events):
        for marker in (fake, "demo phrase", "虚构口令", "demo_error", "demo_argument",
                       "demo_env", "demo_json", "demo_header"):
            assert marker not in text
        assert "open password settings and inspect token counts" in text
        assert "[REDACTED]" in text
    action = json.loads(events.splitlines()[1])["results"][0]
    assert action["args"]["text"] == "[REDACTED]"
    assert action["verb"] == "type" and not action["ok"]
    assert command.args["text"] == fake and command.raw == f'type "{fake}"'


def test_legacy_credentials_are_masked_on_read_without_rewriting_old_files(tmp_path):
    history = HistoryStore(tmp_path, session_id="legacy")
    raw = "[2026-01-01 10:00:00.000] [USER:voice] sign in password=demo_old\n"
    history.history_path.write_text(raw, encoding="utf-8")
    recalled = history.recall_window(range_kind="entries", range_start=1, range_end=1)
    for text in (history.read_tail(), history.search("sign in"), recalled.format_text(),
                 history.build_startup_digest()):
        assert "sign in" in text and "demo_old" not in text
    assert history.history_path.read_text(encoding="utf-8") == raw


def test_redaction_survives_preview_truncation_and_repeated_reads(tmp_path):
    history = HistoryStore(tmp_path, session_id="preview")
    output = 'password="' + "demo_long " * 150 + '"'
    history.log_bash("example", exit_code=0, elapsed_ms=2, stdout=output, stderr="")
    history.log_user_input("Basic settings, password=demo_repeat", source="text")
    saved = history.history_path.read_text(encoding="utf-8")
    assert "demo_long" not in saved + history.events_path.read_text(encoding="utf-8")
    assert "Basic settings" in saved
    assert history.read_tail() == saved.rstrip()
