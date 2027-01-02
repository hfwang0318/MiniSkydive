import json
import shutil
import subprocess

import pytest

from skydive_agent.api import console_ui


@pytest.mark.skipif(shutil.which("node") is None, reason="needs Node.js to run the page script")
def test_console_stop_stays_available_during_working_phases() -> None:
    page = next(v for v in vars(console_ui).values() if isinstance(v, str) and "ws.onmessage" in v)
    handler = page.split("ws.onmessage = ", 1)[1].split("ws.onclose", 1)[0].strip().rstrip(";")
    script = f"""
const statusText = {{}}, statusDot = {{}}, stopBtn = {{style: {{}}}};
const handle = {handler};
function update(label, detail) {{
  const msg = {{type: "computer.label.updated", data: {{label, detail}}}};
  handle({{data: JSON.stringify(msg)}});
  return [statusText.textContent, statusDot.className, stopBtn.style.display];
}}
const states = ["Action", "Planning", "Search", "Tool"].map(d => update("Working", d));
states.push(update("Paused"), update("Listening"));
console.log(JSON.stringify(states));
"""
    out = subprocess.run(["node", "-"], input=script, capture_output=True, text=True, encoding="utf-8", timeout=20)
    assert out.returncode == 0, out.stderr
    assert json.loads(out.stdout) == [
        ["ACTION", "dot working", ""],
        ["PLANNING", "dot working", ""],
        ["SEARCH", "dot working", ""],
        ["TOOL", "dot working", ""],
        ["PAUSED", "dot paused", "none"],
        ["LISTENING", "dot", "none"],
    ]


@pytest.mark.skipif(shutil.which("node") is None, reason="needs Node.js to run the page script")
def test_console_logs_only_the_final_user_transcript() -> None:
    page = next(v for v in vars(console_ui).values() if isinstance(v, str) and "ws.onmessage" in v)
    handler = page.split("ws.onmessage = ", 1)[1].split("ws.onclose", 1)[0].strip().rstrip(";")
    events = [
        {"type": "live.transcript", "data": {"role": "user", "text": "open the", "final": False}},
        {"type": "live.transcript", "data": {"role": "user", "text": "open the browser", "final": True}},
        {"type": "say", "data": {"text": "Opening"}},
    ]
    script = f"""
const logs = [];
const addLog = (role, text) => logs.push([role, text]);
const showCaption = () => {{}};
const handle = {handler};
for (const event of {json.dumps(events)}) handle({{data: JSON.stringify(event)}});
console.log(JSON.stringify(logs));
"""
    out = subprocess.run(["node", "-"], input=script, capture_output=True, text=True, encoding="utf-8", timeout=20)
    assert out.returncode == 0, out.stderr
    assert json.loads(out.stdout) == [["user", "open the browser"], ["say", "Opening"]]
