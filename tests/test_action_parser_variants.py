"""Regression tests for common model formatting deviations in the streaming action parser."""
from __future__ import annotations

from skydive_agent.actions.parser import LineActionParser, parse_action_line


def test_wait_accepts_unit_suffixes_and_decimals() -> None:
    assert parse_action_line("wait 500").args == {"ms": 500}
    assert parse_action_line("wait 500ms").args == {"ms": 500}
    assert parse_action_line("wait 1s").args == {"ms": 1000}
    assert parse_action_line("wait 1.5s").args == {"ms": 1500}
    assert parse_action_line("wait 0.25s").args == {"ms": 250}
    assert parse_action_line("wait 99s").args == {"ms": 10_000}  # clamped as before
    assert parse_action_line("wait soon") is None


def test_comma_and_tuple_coordinates_for_pointer_actions() -> None:
    for line, verb, x, y in [
        ("click 100,200", "click", 100, 200),
        ("move 100,200", "move", 100, 200),
        ("double_click 100,200", "double_click", 100, 200),
        ("right_click 100,200", "right_click", 100, 200),
        ("click 100, 200", "click", 100, 200),
        ("click 100;200", "click", 100, 200),
    ]:
        cmd = parse_action_line(line)
        assert cmd is not None and cmd.verb == verb
        assert (cmd.args["x"], cmd.args["y"]) == (x, y)

    drag = parse_action_line("drag 10,20 30,40")
    assert drag is not None and drag.verb == "drag"
    assert drag.args == {"x1": 10, "y1": 20, "x2": 30, "y2": 40}

    down = parse_action_line("mouse_down 12,34")
    assert down is not None and down.args == {"x": 12, "y": 34}


def test_click_button_forms() -> None:
    assert parse_action_line("click 100 200 right").args == {"x": 100, "y": 200, "button": "right"}
    assert parse_action_line("click 100,200 right").args == {"x": 100, "y": 200, "button": "right"}
    assert parse_action_line("click 100 200 button=right").args == {"x": 100, "y": 200, "button": "right"}
    assert parse_action_line("click 100 200 middle").args == {"x": 100, "y": 200, "button": "middle"}
    # Default left click keeps the exact 2-key payload expected by executors
    assert parse_action_line("click 100 200").args == {"x": 100, "y": 200}


def test_scroll_accepts_three_arg_shorthand_and_keeps_four_arg_form() -> None:
    shorthand = parse_action_line("scroll 500 500 -300")
    assert shorthand is not None and shorthand.verb == "scroll"
    assert shorthand.args == {"x": 500, "y": 500, "dx": 0, "dy": -300}

    full = parse_action_line("scroll 500 500 0 -300")
    assert full is not None and full.args == {"x": 500, "y": 500, "dx": 0, "dy": -300}

    comma = parse_action_line("scroll 500,500 0,-300")
    assert comma is not None and comma.args == {"x": 500, "y": 500, "dx": 0, "dy": -300}

    assert parse_action_line("scroll 500 500") is None  # still needs a scroll delta


def test_json_line_supports_nested_args_and_action_alias() -> None:
    nested = parse_action_line('{"verb": "click", "args": {"x": 100, "y": 200}}')
    assert nested is not None and nested.verb == "click" and nested.args == {"x": 100, "y": 200}

    alias = parse_action_line('{"action": "scroll", "arguments": {"x": 1, "y": 2, "dx": 0, "dy": -300}}')
    assert alias is not None and alias.verb == "scroll"
    assert alias.args == {"x": 1, "y": 2, "dx": 0, "dy": -300}

    flat = parse_action_line('{"verb": "click", "x": 10, "y": 20}')
    assert flat is not None and flat.args == {"x": 10, "y": 20}

    # A JSON array is not an action and must be ignored rather than raising
    assert parse_action_line("[1, 2, 3]") is None


def test_streaming_parser_emits_variant_lines_in_order() -> None:
    parser = LineActionParser()
    out = parser.feed("scroll 500,500 -300\nwait 250ms\nclick 100,200 right\n")
    out += parser.flush()
    assert [c.verb for c in out] == ["scroll", "wait", "click"]
    assert out[0].args == {"x": 500, "y": 500, "dx": 0, "dy": -300}
    assert out[1].args == {"ms": 250}
    assert out[2].args == {"x": 100, "y": 200, "button": "right"}


def test_invalid_durations_do_not_interrupt_streaming():
    parser = LineActionParser()
    out = parser.feed('wait xs\nwait NaNs\nwait infs\n{"action":"wait","args":{"ms":"oops"}}\nwait 2s\n')
    assert [cmd.args for cmd in out] == [{"ms": 2000}]
    assert parse_action_line('{"action":"wait","parameters":{"ms":"0.25s"}}').args == {"ms": 250}


def test_trailing_comments_are_not_pointer_arguments():
    assert parse_action_line("click (1, 2) # right").args == {"x": 1, "y": 2}
    assert parse_action_line("scroll 1,2 -30 # test").args == {"x": 1, "y": 2, "dx": 0, "dy": -30}
    assert parse_action_line("click 1 2 unknown").args == {"x": 1, "y": 2}


def test_ambiguous_json_does_not_dispatch():
    assert parse_action_line('{"verb":"click","action":"move","x":1,"y":2}') is None
    assert parse_action_line('{"action":"click","x":1,"args":{"x":2,"y":3}}') is None
    assert parse_action_line('{"action":"click","args":"oops"}') is None
