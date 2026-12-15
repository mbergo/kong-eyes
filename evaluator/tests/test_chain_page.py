"""The 3D chain page draws no new request once the route has gone silent.

The rule is one small function inside the page; it is taken from the page as shipped and run with node.
"""
import json
import pathlib
import re
import shutil
import subprocess

import pytest

PAGE = pathlib.Path(__file__).resolve().parents[1] / "app" / "static" / "chain.html"


def quiet(now, last_at, idle_s):
    source = re.search(r"function trafficQuiet\(.*?\) \{.*?\}", PAGE.read_text(encoding="utf-8"))
    assert source, "trafficQuiet is missing from chain.html"
    arg = "undefined" if last_at is None else json.dumps(last_at)
    out = subprocess.run(
        ["node", "-e", "%s; console.log(trafficQuiet(%s, %s, %s))" % (source.group(0), json.dumps(now), arg, json.dumps(idle_s))],
        capture_output=True, text=True, check=True, timeout=20,
    )
    return out.stdout.strip() == "true"


pytestmark = pytest.mark.skipif(shutil.which("node") is None, reason="node is not installed")


def test_a_recent_request_keeps_the_flow_running():
    assert quiet(now=100.0, last_at=97.0, idle_s=5) is False


def test_silence_longer_than_the_limit_pauses_the_flow():
    assert quiet(now=100.0, last_at=94.0, idle_s=5) is True


def test_the_limit_itself_is_not_yet_quiet():
    assert quiet(now=100.0, last_at=95.0, idle_s=5) is False


def test_a_route_the_gateway_list_does_not_know_is_not_paused():
    assert quiet(now=100.0, last_at=None, idle_s=5) is False


def page_js(*names):
    """The named functions, taken from the page as shipped."""
    text, out = PAGE.read_text(encoding="utf-8"), []
    for n in names:
        m = re.search(r"^function %s\(.*?^}" % n, text, re.S | re.M)
        assert m, n + " is missing from chain.html"
        out.append(m.group(0))
    return "\n".join(out)


def run(names, expr):
    out = subprocess.run(["node", "-e", page_js(*names) + "; console.log(JSON.stringify(%s))" % expr],
                         capture_output=True, text=True, check=True, timeout=20)
    return json.loads(out.stdout)


GS = [{"name": "ai-jev-guard", "label": "Decision guard"}, {"name": "onyx", "label": "onyx"}]


def test_a_served_request_is_one_green_dot_that_goes_straight_through():
    f = run(["fateOf"], "fateOf(%s, %s)" % (json.dumps({"result": "served", "decisions": [], "flagged": []}), json.dumps(GS)))
    assert f == {"stopAt": -1, "waitAt": -1, "flagged": False}


def test_a_stopped_request_falls_at_the_guardrail_that_stopped_it_by_name_or_label():
    by_name = run(["fateOf"], "fateOf(%s, %s)" % (json.dumps({"result": "stopped by onyx", "stopped_by": "onyx"}), json.dumps(GS)))
    by_label = run(["fateOf"], "fateOf(%s, %s)" % (json.dumps({"result": "stopped by Decision guard", "stopped_by": "Decision guard"}), json.dumps(GS)))
    assert by_name["stopAt"] == 1 and by_label["stopAt"] == 0


def test_an_alert_only_flag_lets_the_dot_through_in_yellow():
    req = {"result": "served", "flagged": [{"guardrail": "ai-jev-guard", "rule": "social_security_number"}]}
    f = run(["fateOf"], "fateOf(%s, %s)" % (json.dumps(req), json.dumps(GS)))
    assert f["stopAt"] == -1 and f["flagged"] is True
    assert "d.flagged ? col.flag : col.ok" in PAGE.read_text(encoding="utf-8")


def test_a_stopped_request_is_never_yellow():
    req = {"result": "stopped by onyx", "stopped_by": "onyx", "flagged": [{"guardrail": "ai-jev-guard"}]}
    assert run(["fateOf"], "fateOf(%s, %s)" % (json.dumps(req), json.dumps(GS)))["flagged"] is False


def test_each_request_is_drawn_once_and_in_the_order_it_happened():
    expr = """(function(){ var known = {}; var a = freshRequests([{id:"b",at_ms:2},{id:"a",at_ms:1}], known);
      var b = freshRequests([{id:"c",at_ms:3},{id:"b",at_ms:2},{id:"a",at_ms:1}], known);
      return [a.map(function(r){return r.id}), b.map(function(r){return r.id})]; })()"""
    assert run(["freshRequests"], expr) == [["a", "b"], ["c"]]


def test_dots_come_from_requests_and_not_from_rates():
    text = PAGE.read_text(encoding="utf-8")
    assert "spawn(t, queue.shift())" in text
    assert "Math.random() < g.stopped / g.reached" not in text
    # what was already there when the page opened is not replayed
    assert "seen === null || seenRoute !== asked" in text
