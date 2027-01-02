"""DeepSeek DSML compatibility in the streaming action parser."""

import pytest

from skydive_agent.actions.parser import LineActionParser, parse_action_line


def invoke(verb, **params):
    fields = "".join(
        f'<｜｜DSML｜｜ parameter name="{key}" string="false">{value}</｜｜DSML｜｜ parameter>\n'
        for key, value in params.items()
    )
    return f'<｜｜DSML｜｜ invoke name="{verb}">\n{fields}</｜｜DSML｜｜ invoke>'


def streamed(*chunks):
    parser = LineActionParser()
    commands = [cmd for chunk in chunks for cmd in parser.feed(chunk)] + parser.flush()
    assert parser.flush() == []
    return [cmd.raw for cmd in commands]


@pytest.mark.parametrize("bars", ["｜｜", "||", "｜", "|"])
@pytest.mark.parametrize("wrapped", [True, False])
def test_dsml_streaming_click(bars, wrapped):
    raw = invoke("click", X=1010, Y=430) + "\n</｜｜DSML｜｜ calls>"
    if wrapped:
        raw = "<｜｜DSML｜｜ calls>\n" + raw
    raw = raw.replace("｜｜", bars)
    assert streamed(raw) == streamed(*raw) == ["click 1010 430"]


def test_compact_calls_keep_parameters_separate():
    raw = (invoke("click", y=430, x=1010) + invoke("type", text="a || b ｜｜ c")).replace("\n", "")
    assert streamed(raw) == ["click 1010 430", 'type "a || b ｜｜ c"']
    cmd = parse_action_line(invoke("click", x=1010, y=430).replace("\n", ""))
    assert cmd and cmd.args == {"x": 1010, "y": 430}


def test_mixed_commands_and_legacy_inline_form():
    assert streamed(invoke("click", x=18, y=23), '\npress enter\n') == ["click 18 23", "press enter"]
    assert streamed('<||DSML|| invoke name="click" 18 23</||DSML|| parameter>') == ["click 18 23"]
    text = 'type "a || b <｜｜DSML｜｜ calls> c"'
    assert streamed(text) == [text]


def test_no_early_or_duplicate_action():
    parser = LineActionParser()
    body, closing = invoke("type", text="hello").rsplit("\n", 1)
    assert parser.feed(body + "\n") == []
    assert [cmd.raw for cmd in parser.feed(closing + "\n")] == ['type "hello"']
    assert parser.flush() == []
    assert streamed(body) == []
    assert streamed(invoke("click", x=1)) == []
    assert streamed(invoke("click", x=1, X=2, y=3)) == []


def test_incomplete_block_never_borrows_coordinates():
    truncated = invoke("click", x=18).rsplit("\n", 1)[0]
    assert streamed(truncated, "\n", invoke("click", y=34)) == []
    assert streamed(truncated, "\n", invoke("move", x=30, y=40)) == ["move 30 40"]


@pytest.mark.parametrize(("verb", "params", "expected"), [
    ("press", {"key": "enter"}, "press enter"),
    ("scroll", {"x": 10, "y": 20, "dy": -3}, "scroll 10 20 0 -3"),
    ("drag", {"x1": 10, "y1": 20, "x2": 30, "y2": 40}, "drag 10 20 30 40"),
    ("wait", {"ms": 120}, "wait 120"),
    ("say", {"message": "你好"}, 'say "你好"'),
])
def test_named_parameters(verb, params, expected):
    assert streamed(invoke(verb, **params)) == [expected]


def test_compact_wrapper_and_multiline_text():
    compact = "<||DSML|| calls>" + invoke("click", x=1, y=2).replace("\n", "") + "</||DSML|| calls>"
    assert streamed(compact) == ["click 1 2"]
    assert parse_action_line(compact).raw == "click 1 2"
    assert streamed(invoke("type", text="a\n\n  b")) == ['type "a\\n\\n  b"']
    assert streamed(invoke("click", x="1 2", y="3")) == []
    assert streamed(invoke("click", x="inf", y="3")) == []


def test_variants_and_dsml_share_the_same_stream():
    raw = "\n".join([
        invoke("click", x=1, y=2, button="right"),
        invoke("wait", duration="0.25s"),
        "scroll 1,2 -30",
        invoke("mouse_up", x=3, y=4),
        '{"action":"move","parameters":{"x":5,"y":6}}',
    ])
    parser = LineActionParser()
    out = [cmd for char in raw for cmd in parser.feed(char)] + parser.flush()
    assert [(cmd.verb, cmd.args) for cmd in out] == [
        ("click", {"x": 1, "y": 2, "button": "right"}),
        ("wait", {"ms": 250}),
        ("scroll", {"x": 1, "y": 2, "dx": 0, "dy": -30}),
        ("mouse_up", {"x": 3, "y": 4}),
        ("move", {"x": 5, "y": 6}),
    ]
    assert streamed(invoke("click", x="1,2", y="3")) == []
