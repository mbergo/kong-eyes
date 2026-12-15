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


def test_the_page_never_spawns_a_dot_while_quiet():
    text = PAGE.read_text(encoding="utf-8")
    assert "flow.req && !idle &&" in text
    # the silence limit can never be shorter than the poll interval
    assert "Math.max(POLL_S + 1," in text
