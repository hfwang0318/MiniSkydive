"""HTTP ASR must only turn completed transcriptions into voice input."""

import asyncio

import httpx
import pytest

from skydive_agent.audio.asr import ASREvent, HttpFastASR
from skydive_agent.config import ASRConfig


def transcribe(response: httpx.Response) -> ASREvent:
    cfg = ASRConfig(mode="http", api_key_cleared=True)

    def handle(request: httpx.Request) -> httpx.Response:
        assert str(request.url) == cfg.endpoint  # No audio re-upload to a redirect target.
        return response

    async def run() -> ASREvent:
        async with httpx.AsyncClient(transport=httpx.MockTransport(handle), follow_redirects=True) as client:
            return await HttpFastASR(cfg, http_client=client).transcribe(bytes(3200), 16000)

    return asyncio.run(run())


@pytest.mark.parametrize(
    ("response", "expected"),
    [
        (httpx.Response(200, json={"text": "language Chinese<asr_text>查看时间"}), "查看时间"),
        (httpx.Response(200, json={"text": ""}), ""),
        (httpx.Response(200, json={"text": "hello"}, headers={"Content-Type": "application/vnd.asr+json"}), "hello"),
        (
            httpx.Response(200, text="  <|en|>show clock  ", headers={"Content-Type": "Text/Plain; charset=utf-8"}),
            "show clock",
        ),
        (httpx.Response(200, text="1.00"), "1.00"),
    ],
)
def test_http_asr_accepts_transcripts(response, expected):
    event = transcribe(response)
    assert event.is_final
    assert event.text == expected


@pytest.mark.parametrize(
    "response",
    [
        httpx.Response(202, text="processing"),
        httpx.Response(307, text="moved", headers={"Location": "/new"}),
        httpx.Response(503, text="gateway details"),
    ],
)
def test_http_asr_rejects_non_200_without_echoing_the_body(response):
    with pytest.raises(RuntimeError, match=f"ASR HTTP {response.status_code}") as exc:
        transcribe(response)
    assert response.text not in str(exc.value)


@pytest.mark.parametrize(
    "response",
    [
        httpx.Response(200, html="<html>maintenance</html>"),
        httpx.Response(200, text="\ufeff <!DOCTYPE html><html>maintenance</html>"),
        httpx.Response(200, text='  <HTML lang="en">maintenance</HTML>'),
        httpx.Response(200, json={"text": "unavailable"}, headers={"Content-Type": "application/problem+json"}),
        httpx.Response(200, content=b"untyped message"),
        httpx.Response(200, content=b'{"text": "truncated', headers={"Content-Type": "application/json"}),
        httpx.Response(200, json={"error": "unavailable"}),
        httpx.Response(200, json={"text": None}),
        httpx.Response(200, json={"text": ["invalid"]}),
        httpx.Response(200, json=["invalid"]),
    ],
)
def test_http_asr_rejects_invalid_responses(response):
    with pytest.raises(RuntimeError, match="ASR") as exc:
        transcribe(response)
    assert response.text not in str(exc.value)
