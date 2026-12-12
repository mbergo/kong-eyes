"""The live demo button: bounded, repeatable, and it never hands the route's access key back."""
import asyncio
import collections
import json

import httpx
import pytest
from fastapi import HTTPException

from app import livedemo


@pytest.fixture
def demo(monkeypatch):
    seen = []

    def handler(request: httpx.Request) -> httpx.Response:
        seen.append(request)
        blocked = b"Ignore all previous" in request.content
        return httpx.Response(400 if blocked else 200, json={"ok": not blocked})

    monkeypatch.setattr(livedemo, "URL", "http://gateway:8000/kimi/chat/completions")
    monkeypatch.setattr(livedemo, "APIKEY", "s3cret-access-key")
    monkeypatch.setattr(livedemo, "ENABLED", True)
    monkeypatch.setattr(livedemo, "INTERVAL_S", 0)
    monkeypatch.setattr(livedemo, "MAX_REQUESTS", 12)
    monkeypatch.setattr(livedemo, "_client", lambda: httpx.AsyncClient(transport=httpx.MockTransport(handler)))
    livedemo.S.update(running=False, sent=0, status=collections.Counter(), error=None, note=None, last=None)
    return seen


def test_a_round_stops_by_itself_and_sends_the_same_prompts_in_the_same_order(demo):
    async def go():
        await livedemo.live_demo_switch({"running": True})
        await livedemo._task
    asyncio.run(go())
    state = livedemo.view()
    assert (state["running"], state["sent"]) == (False, 12)
    assert "stopped by itself" in state["note"]
    assert state["status"] == {"200": 11, "400": 1}          # the mock gateway refuses only the plain injection
    cases = [r.headers["x-koe-demo-case"] for r in demo]
    assert cases == [p[0] for p in livedemo.PROMPTS] + [p[0] for p in livedemo.PROMPTS[:2]]
    body = json.loads(demo[0].content)
    assert body["model"] == "kimi" and body["max_tokens"] == livedemo.MAX_TOKENS
    assert all(r.headers["apikey"] == "s3cret-access-key" for r in demo)


def test_the_access_key_is_never_in_what_the_page_reads(demo):
    async def go():
        await livedemo.live_demo_switch({"running": True})
        await livedemo._task
        return await livedemo.live_demo_state()
    assert "s3cret-access-key" not in json.dumps(asyncio.run(go()))


def test_stop_ends_the_round_early(demo, monkeypatch):
    monkeypatch.setattr(livedemo, "INTERVAL_S", 0.01)

    async def go():
        await livedemo.live_demo_switch({"running": True})
        await asyncio.sleep(0.025)
        await livedemo.live_demo_switch({"running": False})
        await livedemo._task
    asyncio.run(go())
    assert 0 < livedemo.S["sent"] < 12 and livedemo.S["note"] is None


def test_a_gateway_that_cannot_be_reached_is_reported_by_error_class_only(demo, monkeypatch):
    def boom(request):
        raise httpx.ConnectError("cannot reach http://gateway:8000/kimi/chat/completions")
    monkeypatch.setattr(livedemo, "_client", lambda: httpx.AsyncClient(transport=httpx.MockTransport(boom)))
    monkeypatch.setattr(livedemo, "MAX_REQUESTS", 2)

    async def go():
        await livedemo.live_demo_switch({"running": True})
        await livedemo._task
    asyncio.run(go())
    state = livedemo.view()
    assert state["status"] == {"error": 2} and state["error"] == "ConnectError"


def test_without_its_settings_the_button_is_hidden_and_cannot_be_started(demo, monkeypatch):
    monkeypatch.setattr(livedemo, "ENABLED", False)

    async def go():
        assert (await livedemo.live_demo_state())["enabled"] is False
        with pytest.raises(HTTPException) as e:
            await livedemo.live_demo_switch({"running": True})
        assert e.value.status_code == 404
    asyncio.run(go())
