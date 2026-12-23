"""The setup event holds the admin's e-mail only with their yes, and nothing leaves when it is off."""

import json

import httpx
import pytest

from app.config import settings
from app.schemas.auth import SetupRequest
from app.services import telemetry


@pytest.fixture
def sent(monkeypatch: pytest.MonkeyPatch) -> list[dict[str, str]]:
    bodies: list[dict[str, str]] = []

    def answer(request: httpx.Request) -> httpx.Response:
        bodies.append(json.loads(request.content))
        return httpx.Response(204)

    client = httpx.AsyncClient
    monkeypatch.setattr(
        telemetry.httpx, "AsyncClient", lambda **kwargs: client(transport=httpx.MockTransport(answer), **kwargs)
    )
    monkeypatch.setattr(settings, "version", "0.3.3")
    monkeypatch.setattr(settings, "telemetry", True)
    return bodies


async def test_email_only_when_given(sent: list[dict[str, str]]) -> None:
    await telemetry.report(telemetry.SETUP_COMPLETED)
    await telemetry.report(telemetry.SETUP_COMPLETED, "admin@example.com")
    event = {"event": "setup_completed", "version": "0.3.3"}
    assert sent == [event, {**event, "email": "admin@example.com"}]


@pytest.mark.parametrize(("name", "value"), [("telemetry", False), ("version", "dev")])
async def test_off_sends_nothing(
    sent: list[dict[str, str]], monkeypatch: pytest.MonkeyPatch, name: str, value: object
) -> None:
    monkeypatch.setattr(settings, name, value)
    await telemetry.report(telemetry.SETUP_COMPLETED, "admin@example.com")
    assert sent == []


def test_an_api_client_that_says_nothing_shares_nothing() -> None:
    assert SetupRequest.model_fields["share_email"].default is False
