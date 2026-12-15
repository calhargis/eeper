"""The APNs send path for the iPhone app. A throwaway P-256 key, made in the test, signs
the provider token, and an ``httpx.MockTransport`` stands in for Apple, so nothing
reaches the network. Covered: the host for each environment, the headers, the payload,
the reuse of the provider token, what each answer from Apple means, and a key that
cannot be read. The worker's policy (quiet hours, the push toggle, the rate limit) is
in test_nudge_worker.py.
"""

from __future__ import annotations

import json
import logging
from datetime import UTC, datetime
from pathlib import Path
from typing import Any

import httpx
import jwt
import pytest
from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric import ec
from sqlalchemy import select
from sqlalchemy.ext.asyncio import async_sessionmaker, create_async_engine

from eeper.api import apns_service, push_service
from eeper.api.apns_service import ApnsSender
from eeper.api.config import Settings
from eeper.api.event_hub import EventHub
from eeper.api.models import ApiToken, Base, Event, PushDevice, User
from eeper.api.nudge_worker import NudgeWorker

KEY_ID, TEAM_ID, TOPIC = "ABC123DEFG", "TEAM123456", "com.example.eeper"
DEVICE_TOKEN = "0a" * 32
EVENT_TS = datetime(2026, 1, 9, 3, 0, tzinfo=UTC)
T0 = 1_700_000_000.0  # the fake clock starts here


def _write_key(path: Path) -> ec.EllipticCurvePublicKey:
    """Write a new signing key in the form Apple gives out (PKCS#8 PEM, a .p8 file)."""
    key = ec.generate_private_key(ec.SECP256R1())
    path.write_bytes(
        key.private_bytes(
            serialization.Encoding.PEM,
            serialization.PrivateFormat.PKCS8,
            serialization.NoEncryption(),
        )
    )
    return key.public_key()


def _settings(key_path: Path, database_url: str = "postgresql+asyncpg://unused") -> Settings:
    return Settings(
        database_url=database_url,
        secret_key="x" * 16,
        apns_key_path=str(key_path),
        apns_key_id=KEY_ID,
        apns_team_id=TEAM_ID,
        apns_topic=TOPIC,
    )


class Apple:
    """Stands in for APNs: records each request and answers with the chosen status."""

    def __init__(self, status: int = 200, reason: str | None = None) -> None:
        self.status, self.reason = status, reason
        self.requests: list[httpx.Request] = []

    def __call__(self, request: httpx.Request) -> httpx.Response:
        self.requests.append(request)
        if self.reason is None:
            return httpx.Response(self.status)
        return httpx.Response(self.status, json={"reason": self.reason})


class Clock:
    def __init__(self) -> None:
        self.now = T0

    def __call__(self) -> float:
        return self.now


def _sender(settings: Settings, apple: Apple, clock: Clock | None = None) -> ApnsSender:
    return ApnsSender(settings, transport=httpx.MockTransport(apple), clock=clock or Clock())


def _device(environment: str = "production") -> PushDevice:
    return PushDevice(
        id=1,
        api_token_id=1,
        user_id=1,
        platform="apns",
        device_token=DEVICE_TOKEN,
        environment=environment,
    )


def _event(event_id: int = 7, event_type: str = "sound_elevated") -> Event:
    return Event(
        id=event_id, ts=EVENT_TS, camera_id=3, type=event_type, value="elevated", confidence=0.9
    )


def _bearer(request: httpx.Request) -> str:
    scheme, _, token = request.headers["authorization"].partition(" ")
    assert scheme == "bearer"
    return token


def test_is_configured_needs_all_four_settings(tmp_path: Path) -> None:
    assert apns_service.is_configured(_settings(tmp_path / "key.p8")) is True
    for name in ("apns_key_path", "apns_key_id", "apns_team_id", "apns_topic"):
        settings = _settings(tmp_path / "key.p8")
        setattr(settings, name, "")
        assert apns_service.is_configured(settings) is False, name
    # The default is off.
    assert apns_service.is_configured(Settings(database_url="x", secret_key="x" * 16)) is False


@pytest.mark.parametrize(
    ("environment", "host"),
    [("production", "api.push.apple.com"), ("development", "api.sandbox.push.apple.com")],
)
async def test_host_follows_the_device_environment(
    tmp_path: Path, environment: str, host: str
) -> None:
    _write_key(tmp_path / "key.p8")
    apple = Apple()
    sender = _sender(_settings(tmp_path / "key.p8"), apple)
    assert await sender.send_nudge(_device(environment), _event()) == "sent"
    (request,) = apple.requests
    assert request.method == "POST"
    assert str(request.url) == f"https://{host}/3/device/{DEVICE_TOKEN}"


async def test_headers_and_the_signed_provider_token(tmp_path: Path) -> None:
    public_key = _write_key(tmp_path / "key.p8")
    apple = Apple()
    sender = _sender(_settings(tmp_path / "key.p8"), apple)
    assert await sender.send_nudge(_device(), _event(event_id=7)) == "sent"
    (request,) = apple.requests
    assert request.headers["apns-topic"] == TOPIC
    assert request.headers["apns-push-type"] == "alert"
    assert request.headers["apns-priority"] == "10"
    assert request.headers["apns-collapse-id"] == "e7"
    # The nudge is not kept for a phone that is off for more than 10 minutes.
    assert request.headers["apns-expiration"] == str(int(EVENT_TS.timestamp()) + 600)

    token = _bearer(request)
    assert jwt.get_unverified_header(token) == {"alg": "ES256", "kid": KEY_ID, "typ": "JWT"}
    # The signature is checked with the public half of the key on disk.
    assert jwt.decode(token, public_key, algorithms=["ES256"]) == {"iss": TEAM_ID, "iat": int(T0)}


@pytest.mark.parametrize("event_type", ["sound_elevated", "cry_detected", "something_new"])
async def test_payload_is_the_nudge_copy_and_nothing_about_the_camera(
    tmp_path: Path, event_type: str
) -> None:
    _write_key(tmp_path / "key.p8")
    apple = Apple()
    sender = _sender(_settings(tmp_path / "key.p8"), apple)
    assert await sender.send_nudge(_device(), _event(7, event_type)) == "sent"
    title, body = push_service.nudge_copy(event_type)
    # The whole payload: no camera, no clip, no picture.
    assert json.loads(apple.requests[0].content) == {
        "aps": {
            "alert": {"title": title, "body": body},
            "sound": "default",
            "thread-id": "nudges",
            "interruption-level": "time-sensitive",
        },
        "event_id": 7,
        "type": event_type,
    }


async def test_provider_token_is_reused_for_50_minutes(tmp_path: Path) -> None:
    public_key = _write_key(tmp_path / "key.p8")
    apple, clock = Apple(), Clock()
    sender = _sender(_settings(tmp_path / "key.p8"), apple, clock)
    for seconds in (0, 60, 50 * 60 - 1, 50 * 60, 50 * 60 + 1):
        clock.now = T0 + seconds
        assert await sender.send_nudge(_device(), _event()) == "sent"
    first, second, third, fourth, fifth = (_bearer(r) for r in apple.requests)
    assert first == second == third
    assert fourth != first  # 50 minutes old: a new one is signed
    assert fifth == fourth
    claims = jwt.decode(fourth, public_key, algorithms=["ES256"])
    assert claims == {"iss": TEAM_ID, "iat": int(T0) + 50 * 60}


@pytest.mark.parametrize(
    ("status", "reason", "result"),
    [
        (410, "Unregistered", "gone"),
        (410, None, "gone"),
        (400, "BadDeviceToken", "gone"),
        (400, "Unregistered", "gone"),
        (400, "BadTopic", "failed"),
        (403, "InvalidProviderToken", "failed"),
        (429, "TooManyRequests", "failed"),
        (500, "InternalServerError", "failed"),
        (503, None, "failed"),
    ],
)
async def test_what_each_answer_from_apple_means(
    tmp_path: Path, status: int, reason: str | None, result: str
) -> None:
    _write_key(tmp_path / "key.p8")
    apple = Apple(status, reason)
    sender = _sender(_settings(tmp_path / "key.p8"), apple)
    assert await sender.send_nudge(_device(), _event()) == result
    assert len(apple.requests) == 1


# RuntimeError stands for any error that is not from httpx: it must not get out either.
@pytest.mark.parametrize("error", [httpx.ConnectError("no route"), RuntimeError("not httpx")])
async def test_an_error_during_the_send_is_a_failed_send(tmp_path: Path, error: Exception) -> None:
    _write_key(tmp_path / "key.p8")

    def unreachable(request: httpx.Request) -> httpx.Response:
        raise error

    sender = ApnsSender(_settings(tmp_path / "key.p8"), transport=httpx.MockTransport(unreachable))
    assert await sender.send_nudge(_device(), _event()) == "failed"


async def test_a_bad_topic_setting_is_a_failed_send(tmp_path: Path) -> None:
    # A zero-width space pasted with the bundle id cannot go in a header. The error
    # comes before any request, and it is not an httpx error.
    _write_key(tmp_path / "key.p8")
    settings = _settings(tmp_path / "key.p8")
    settings.apns_topic = TOPIC + "\u200b"
    apple = Apple()
    assert await _sender(settings, apple).send_nudge(_device(), _event()) == "failed"
    assert apple.requests == []


async def test_the_client_uses_http2_and_a_timeout(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    # The mock transport hides both, so read what the sender asks httpx for. APNs accepts
    # only HTTP/2, and a call that hangs must not hold the nudge worker.
    _write_key(tmp_path / "key.p8")
    asked: list[dict[str, Any]] = []
    real_client = httpx.AsyncClient

    def recorder(**kwargs: Any) -> httpx.AsyncClient:
        asked.append(kwargs)
        return real_client(**kwargs)

    monkeypatch.setattr(httpx, "AsyncClient", recorder)
    sender = _sender(_settings(tmp_path / "key.p8"), Apple())
    assert await sender.send_nudge(_device(), _event()) == "sent"
    assert await sender.send_nudge(_device(), _event()) == "sent"
    await sender.aclose()
    (kwargs,) = asked  # one client, used again for the second send
    assert kwargs["http2"] is True
    assert kwargs["timeout"] == 10


async def test_an_expired_provider_token_is_signed_again_for_the_retry(tmp_path: Path) -> None:
    _write_key(tmp_path / "key.p8")
    apple = Apple(403, "ExpiredProviderToken")
    sender = _sender(_settings(tmp_path / "key.p8"), apple)
    assert await sender.send_nudge(_device(), _event()) == "failed"
    apple.status, apple.reason = 200, None
    assert await sender.send_nudge(_device(), _event()) == "sent"
    first, second = (_bearer(r) for r in apple.requests)
    assert first != second


async def test_a_key_that_cannot_be_used_turns_apns_off_and_is_logged_once(
    tmp_path: Path, caplog: pytest.LogCaptureFixture
) -> None:
    key_path = tmp_path / "key.p8"
    apple = Apple()
    sender = _sender(_settings(key_path), apple)
    # The "eeper" logger does not propagate once the app is imported, so listen on it.
    log = logging.getLogger("eeper.api.apns_service")
    log.addHandler(caplog.handler)
    try:
        # No file at all.
        assert sender.available() is False
        assert sender.available() is False
        assert await sender.send_nudge(_device(), _event()) == "failed"
        # A file that is not a key.
        key_path.write_text("not a key")
        assert sender.available() is False
    finally:
        log.removeHandler(caplog.handler)
    assert apple.requests == []
    assert len(caplog.records) == 1
    assert "APNs is off" in caplog.records[0].getMessage()

    # The key arrives later: APNs comes on with no restart.
    _write_key(key_path)
    assert sender.available() is True
    assert await sender.send_nudge(_device(), _event()) == "sent"


def test_apns_is_not_available_until_it_is_configured(tmp_path: Path) -> None:
    _write_key(tmp_path / "key.p8")
    settings = _settings(tmp_path / "key.p8")
    settings.apns_topic = ""
    assert _sender(settings, Apple()).available() is False


async def test_a_410_answer_deletes_the_device_row(postgres_url: str, tmp_path: Path) -> None:
    # Through the nudge worker and a real database: Apple says the device token is dead,
    # so the worker deletes the row. Nothing was delivered, and a dead device is no
    # reason to retry, so the nudge ends "suppressed".
    _write_key(tmp_path / "key.p8")
    engine = create_async_engine(postgres_url)
    try:
        async with engine.begin() as conn:
            await conn.run_sync(Base.metadata.drop_all)
            await conn.run_sync(Base.metadata.create_all)
        sessionmaker = async_sessionmaker(engine, expire_on_commit=False)
        async with sessionmaker() as s:
            user = User(household_id="default", username="u", password_hash="x", role="admin")
            s.add(user)
            await s.flush()
            token = ApiToken(user_id=user.id, name="iphone", token_hash="h", scopes="view")
            s.add(token)
            await s.flush()
            s.add(
                PushDevice(
                    api_token_id=token.id,
                    user_id=user.id,
                    platform="apns",
                    device_token=DEVICE_TOKEN,
                    environment="production",
                )
            )
            event = Event(
                ts=datetime.now(UTC),
                camera_id=1,
                type="sound_elevated",
                value="elevated",
                confidence=0.9,
                nudge_status="pending",
            )
            s.add(event)
            await s.commit()

        apple = Apple(410, "Unregistered")
        settings = _settings(tmp_path / "key.p8", database_url=postgres_url)
        sender = ApnsSender(settings, transport=httpx.MockTransport(apple))
        await NudgeWorker(sessionmaker, settings, EventHub(), apns=sender)._process_pending()

        assert len(apple.requests) == 1
        async with sessionmaker() as s:
            assert (await s.execute(select(PushDevice))).scalars().all() == []
            stored = (await s.execute(select(Event).where(Event.id == event.id))).scalar_one()
            assert stored.nudge_status == "suppressed"
    finally:
        await engine.dispose()
