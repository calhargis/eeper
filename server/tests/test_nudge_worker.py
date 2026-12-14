"""Nudge-worker tests (M2.4) against a real Postgres — the DB-as-queue crash-safety
properties: reconciliation delivers without NOTIFY, delivery is exactly-once across a
restart, a rolled-back insert produces no side effects, and the per-user policy
(enable + quiet hours) and per-camera rate limit gate push. The push send itself is
faked (a recorder) — the real VAPID/HTTP path is covered by test_push_send.py; here we
test the queue + policy logic deterministically. APNs (the iPhone app) uses the real
sender on a mock transport, so no request leaves the test: the same policy must gate it.
"""

from __future__ import annotations

import asyncio
from collections.abc import AsyncIterator
from dataclasses import dataclass, field
from datetime import UTC, datetime, timedelta
from pathlib import Path
from typing import Any

import httpx
import pytest
import pytest_asyncio
from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric import ec
from sqlalchemy import func, select
from sqlalchemy.ext.asyncio import AsyncSession, async_sessionmaker, create_async_engine

from eeper.api import push_service
from eeper.api.apns_service import ApnsSender
from eeper.api.config import Settings
from eeper.api.db import _EVENT_COLUMN_MIGRATION, _EVENT_NOTIFY_SQL
from eeper.api.event_hub import EventHub
from eeper.api.models import (
    ApiToken,
    Base,
    Event,
    NotificationPreferences,
    PushDevice,
    PushSubscription,
    User,
)
from eeper.api.nudge_worker import NudgeWorker


class RecordingHub(EventHub):
    """An EventHub that records broadcasts instead of touching real sockets."""

    def __init__(self) -> None:
        super().__init__()
        self.messages: list[tuple[str, dict[str, Any]]] = []

    async def broadcast(self, household_id: str, message: dict[str, Any]) -> None:
        self.messages.append((household_id, message))


@dataclass
class Env:
    sessionmaker: async_sessionmaker[AsyncSession]
    settings: Settings
    hub: RecordingHub
    sent: list[tuple[str, dict[str, Any]]] = field(default_factory=list)
    sent_kwargs: list[dict[str, Any]] = field(default_factory=list)
    # The mock APNs: every request that reached it, and the statuses it answers with
    # first (200 after those).
    apns: list[httpx.Request] = field(default_factory=list)
    apns_statuses: list[int] = field(default_factory=list)

    def _apple(self, request: httpx.Request) -> httpx.Response:
        self.apns.append(request)
        return httpx.Response(self.apns_statuses.pop(0) if self.apns_statuses else 200)

    def worker(self) -> NudgeWorker:
        sender = ApnsSender(self.settings, transport=httpx.MockTransport(self._apple))
        return NudgeWorker(self.sessionmaker, self.settings, self.hub, apns=sender)


@pytest_asyncio.fixture
async def env(postgres_url: str, monkeypatch: pytest.MonkeyPatch) -> AsyncIterator[Env]:
    engine = create_async_engine(postgres_url)
    async with engine.begin() as conn:
        await conn.run_sync(Base.metadata.drop_all)
        await conn.run_sync(Base.metadata.create_all)
        for stmt in _EVENT_NOTIFY_SQL:  # the pg_notify trigger (not part of create_all)
            await conn.exec_driver_sql(stmt)
    sessionmaker = async_sessionmaker(engine, expire_on_commit=False)
    settings = Settings(
        database_url=postgres_url,
        secret_key="x" * 16,
        vapid_private_key="test-private-key",  # non-empty => the push path runs
        vapid_subject="mailto:test@eeper.local",
        nudge_post_roll_seconds=3600,  # keep the clip channel from firing (no media here)
        nudge_reconcile_interval_seconds=0.2,
        nudge_min_interval_seconds=60,
    )
    env = Env(sessionmaker=sessionmaker, settings=settings, hub=RecordingHub())

    async def fake_send(sub: PushSubscription, payload: dict[str, Any], **kwargs: Any) -> str:
        env.sent.append((sub.endpoint, dict(payload)))
        env.sent_kwargs.append(kwargs)
        return "sent"

    monkeypatch.setattr(push_service, "send_push", fake_send)
    yield env
    await engine.dispose()


async def _add_user(
    env: Env, endpoint: str | None = "https://push.example/x", **pref_kw: Any
) -> User:
    async with env.sessionmaker() as s:
        user = User(
            household_id="default", username=f"u{endpoint}", password_hash="x", role="admin"
        )
        s.add(user)
        await s.flush()
        if pref_kw:
            s.add(NotificationPreferences(user_id=user.id, **pref_kw))
        if endpoint is not None:
            s.add(PushSubscription(user_id=user.id, endpoint=endpoint, p256dh="p", auth="a"))
        await s.commit()
        return user


def _enable_apns(env: Env, tmp_path: Path) -> None:
    """Turn APNs on, with a throwaway signing key made for this test."""
    key = ec.generate_private_key(ec.SECP256R1())
    key_path = tmp_path / "AuthKey_TEST.p8"
    key_path.write_bytes(
        key.private_bytes(
            serialization.Encoding.PEM,
            serialization.PrivateFormat.PKCS8,
            serialization.NoEncryption(),
        )
    )
    env.settings.apns_key_path = str(key_path)
    env.settings.apns_key_id = "ABC123DEFG"
    env.settings.apns_team_id = "TEAM123456"
    env.settings.apns_topic = "com.example.eeper"


async def _add_device(env: Env, user: User, device_token: str, revoked: bool = False) -> None:
    """Give the user an iPhone: an API token and the push device registered with it."""
    async with env.sessionmaker() as s:
        token = ApiToken(
            user_id=user.id,
            name="iphone",
            token_hash=f"hash-{device_token}",
            scopes="view",
            revoked=revoked,
        )
        s.add(token)
        await s.flush()
        s.add(
            PushDevice(
                api_token_id=token.id,
                user_id=user.id,
                platform="apns",
                device_token=device_token,
                environment="production",
            )
        )
        await s.commit()


async def _device_tokens(env: Env) -> set[str]:
    async with env.sessionmaker() as s:
        return set((await s.execute(select(PushDevice.device_token))).scalars().all())


def _apns_paths(env: Env) -> list[str]:
    return [request.url.path for request in env.apns]


async def _insert_event(env: Env, camera_id: int = 1, ts: datetime | None = None) -> int:
    async with env.sessionmaker() as s:
        ev = Event(
            ts=ts or datetime.now(UTC),
            camera_id=camera_id,
            type="sound_elevated",
            value="elevated",
            confidence=0.9,
            clip_status="pending",
            nudge_status="pending",
            broadcast_status="pending",
        )
        s.add(ev)
        await s.commit()
        return ev.id


async def _event(env: Env, event_id: int) -> Event:
    async with env.sessionmaker() as s:
        return (await s.execute(select(Event).where(Event.id == event_id))).scalar_one()


async def test_reconciliation_delivers_without_notify(env: Env) -> None:
    # A single process pass (the reconciliation poll, no LISTEN involved) delivers a
    # pending event: broadcast to WS clients and push to the subscribed user.
    await _add_user(env)
    event_id = await _insert_event(env)
    await env.worker()._process_pending()
    ev = await _event(env, event_id)
    assert ev.broadcast_status == "sent"
    assert ev.nudge_status == "sent"
    assert len(env.sent) == 1
    assert len(env.hub.messages) == 1


async def test_delivery_is_exactly_once_across_restart(env: Env) -> None:
    # Crash recovery + idempotency: after delivery, a second worker (a restart) must
    # not re-broadcast or re-push — the event's channels are already terminal.
    await _add_user(env)
    await _insert_event(env)
    await env.worker()._process_pending()  # worker A delivers
    assert len(env.sent) == 1
    await env.worker()._process_pending()  # worker B (restart) sees nothing pending
    assert len(env.sent) == 1
    assert len(env.hub.messages) == 1


async def test_rolled_back_event_has_no_side_effects(env: Env) -> None:
    # A transactional NOTIFY only fires on commit; a rolled-back insert leaves no row
    # and the queue delivers nothing.
    await _add_user(env)
    async with env.sessionmaker() as s:
        s.add(
            Event(
                ts=datetime.now(UTC),
                camera_id=1,
                type="sound_elevated",
                value="elevated",
                confidence=0.9,
                clip_status="pending",
                nudge_status="pending",
                broadcast_status="pending",
            )
        )
        await s.flush()
        await s.rollback()
    await env.worker()._process_pending()
    assert env.sent == []
    assert env.hub.messages == []
    async with env.sessionmaker() as s:
        count = (await s.execute(select(func.count()).select_from(Event))).scalar_one()
    assert count == 0


async def test_push_policy_matrix(env: Env) -> None:
    # subscribed + on -> pushed; push disabled -> not; quiet hours now -> not; no
    # subscription -> not. Exactly one push goes out (to the eligible user).
    await _add_user(env, endpoint="https://push/on", push_enabled=True)
    await _add_user(env, endpoint="https://push/off", push_enabled=False)
    now_min = datetime.now(UTC).hour * 60 + datetime.now(UTC).minute
    await _add_user(
        env,
        endpoint="https://push/quiet",
        quiet_hours_enabled=True,
        quiet_hours_start=(now_min - 30) % 1440,
        quiet_hours_end=(now_min + 30) % 1440,
    )
    await _add_user(env, endpoint=None)  # eligible but no subscription
    await _insert_event(env)
    ev_id = await _insert_event(env, ts=datetime.now(UTC) + timedelta(milliseconds=1))
    await env.worker()._process_pending()
    endpoints = {e for e, _ in env.sent}
    assert endpoints == {"https://push/on"}
    ev = await _event(env, ev_id)
    assert ev.nudge_status in ("sent", "suppressed")


async def test_rate_limit_suppresses_a_rapid_second_nudge(env: Env) -> None:
    await _add_user(env)
    base = datetime.now(UTC)
    first = await _insert_event(env, camera_id=5, ts=base)
    second = await _insert_event(env, camera_id=5, ts=base + timedelta(seconds=5))  # within 60s
    await env.worker()._process_pending()
    assert (await _event(env, first)).nudge_status == "sent"
    assert (await _event(env, second)).nudge_status == "suppressed"
    assert len(env.sent) == 1  # only the first pushed


async def test_full_worker_notify_path_delivers(env: Env) -> None:
    # End-to-end through the running worker: LISTEN/NOTIFY (or the startup scan) drives
    # delivery without an explicit _process_pending call.
    await _add_user(env)
    worker = env.worker()
    await worker.start()
    try:
        await _insert_event(env)  # the trigger fires pg_notify on commit
        for _ in range(50):  # up to ~5s
            if env.sent:
                break
            await asyncio.sleep(0.1)
    finally:
        await worker.stop()
    assert len(env.sent) == 1


async def test_transient_push_failure_is_retried_then_terminal(
    env: Env, monkeypatch: pytest.MonkeyPatch
) -> None:
    # A transient send failure keeps the event pending (retryable), unlike a policy
    # suppression; after the attempt cap it goes terminal 'failed'.
    await _add_user(env)
    event_id = await _insert_event(env)

    async def failing_send(*_: object, **__: object) -> str:
        return "failed"

    monkeypatch.setattr(push_service, "send_push", failing_send)
    worker = env.worker()
    for _ in range(2):
        await worker._process_pending()
        assert (await _event(env, event_id)).nudge_status == "pending"  # still retrying
    await worker._process_pending()  # 3rd attempt -> terminal
    assert (await _event(env, event_id)).nudge_status == "failed"


async def test_upgrade_migration_adds_columns_then_trigger_applies(postgres_url: str) -> None:
    # The critical upgrade path: an events table predating the delivery columns must gain
    # them (ADD COLUMN IF NOT EXISTS) so the notify trigger, which references them, can be
    # created without aborting boot.
    engine = create_async_engine(postgres_url)
    try:
        async with engine.begin() as conn:
            await conn.exec_driver_sql("DROP TABLE IF EXISTS events CASCADE")
            await conn.exec_driver_sql(
                "CREATE TABLE events (ts timestamptz NOT NULL, "
                "id bigint GENERATED ALWAYS AS IDENTITY, camera_id bigint, "
                "type varchar(48), value varchar(16), confidence double precision, "
                "PRIMARY KEY (ts, id))"  # an M2.2-era table: no delivery columns
            )
            # The M2.4 forward migration + trigger must apply cleanly (this is exactly
            # what aborted boot before the fix).
            await conn.exec_driver_sql(_EVENT_COLUMN_MIGRATION)
            for stmt in _EVENT_NOTIFY_SQL:
                await conn.exec_driver_sql(stmt)
            rows = (
                await conn.exec_driver_sql(
                    "SELECT column_name FROM information_schema.columns WHERE table_name='events'"
                )
            ).fetchall()
        columns = {r[0] for r in rows}
        assert {"clip_status", "nudge_status", "broadcast_status", "delivery_attempts"} <= columns
    finally:
        await engine.dispose()


# ── APNs (the iPhone app) ───────────────────────────────────────────────────────

PHONE_A, PHONE_B, PHONE_C = "0a" * 32, "0b" * 32, "0c" * 32


async def test_no_apns_key_means_no_apns_call_and_web_push_is_unchanged(env: Env) -> None:
    # The default: no APNs key. A registered phone gets nothing, and the Web Push send is
    # what it was before APNs existed: the same payload and the same arguments.
    user = await _add_user(env)
    await _add_device(env, user, PHONE_A)
    event_id = await _insert_event(env)
    await env.worker()._process_pending()
    assert env.apns == []
    assert env.sent == [
        (
            "https://push.example/x",
            {
                "event_id": event_id,
                "camera_id": 1,
                "type": "sound_elevated",
                "clip_id": None,
                "title": "Sound in the nursery",
                "body": "eeper heard sustained sound. Tap to see the moment.",
                "url": "/tonight",
            },
        )
    ]
    assert env.sent_kwargs == [
        {
            "vapid_private_key": "test-private-key",
            "vapid_subject": "mailto:test@eeper.local",
            "topic": f"e{event_id}",
        }
    ]
    assert (await _event(env, event_id)).nudge_status == "sent"
    assert await _device_tokens(env) == {PHONE_A}  # the row is left alone


async def test_a_missing_apns_key_file_turns_apns_off_and_web_push_goes_on(env: Env) -> None:
    # All four settings are set, but there is no key file. The worker does not crash:
    # APNs is off and Web Push still goes out.
    env.settings.apns_key_path = "/nonexistent/AuthKey.p8"
    env.settings.apns_key_id = "ABC123DEFG"
    env.settings.apns_team_id = "TEAM123456"
    env.settings.apns_topic = "com.example.eeper"
    user = await _add_user(env)
    await _add_device(env, user, PHONE_A)
    event_id = await _insert_event(env)
    await env.worker()._process_pending()
    assert env.apns == []
    assert len(env.sent) == 1
    assert (await _event(env, event_id)).nudge_status == "sent"


async def test_apns_and_web_push_both_get_the_nudge(env: Env, tmp_path: Path) -> None:
    _enable_apns(env, tmp_path)
    user = await _add_user(env)
    await _add_device(env, user, PHONE_A)
    event_id = await _insert_event(env)
    await env.worker()._process_pending()
    assert len(env.sent) == 1
    assert _apns_paths(env) == [f"/3/device/{PHONE_A}"]
    assert env.apns[0].headers["apns-collapse-id"] == f"e{event_id}"
    assert (await _event(env, event_id)).nudge_status == "sent"


async def test_apns_alone_delivers_when_there_is_no_vapid_key(env: Env, tmp_path: Path) -> None:
    _enable_apns(env, tmp_path)
    env.settings.vapid_private_key = ""
    user = await _add_user(env)  # has a browser subscription, but Web Push is off
    await _add_device(env, user, PHONE_A)
    event_id = await _insert_event(env)
    await env.worker()._process_pending()
    assert env.sent == []
    assert _apns_paths(env) == [f"/3/device/{PHONE_A}"]
    assert (await _event(env, event_id)).nudge_status == "sent"


async def test_quiet_hours_and_the_push_toggle_suppress_apns(env: Env, tmp_path: Path) -> None:
    _enable_apns(env, tmp_path)
    off = await _add_user(env, endpoint="https://push/off", push_enabled=False)
    now_min = datetime.now(UTC).hour * 60 + datetime.now(UTC).minute
    quiet = await _add_user(
        env,
        endpoint="https://push/quiet",
        quiet_hours_enabled=True,
        quiet_hours_start=(now_min - 30) % 1440,
        quiet_hours_end=(now_min + 30) % 1440,
    )
    await _add_device(env, off, PHONE_A)
    await _add_device(env, quiet, PHONE_B)
    first = await _insert_event(env)
    await env.worker()._process_pending()
    # Nobody is eligible: neither channel sends, and the nudge is suppressed.
    assert env.apns == []
    assert env.sent == []
    assert (await _event(env, first)).nudge_status == "suppressed"

    # A user with push on and no quiet hours: only that phone gets the next nudge.
    on = await _add_user(env, endpoint="https://push/on", push_enabled=True)
    await _add_device(env, on, PHONE_C)
    second = await _insert_event(env, ts=datetime.now(UTC) + timedelta(milliseconds=1))
    await env.worker()._process_pending()
    assert _apns_paths(env) == [f"/3/device/{PHONE_C}"]
    assert {endpoint for endpoint, _ in env.sent} == {"https://push/on"}
    assert (await _event(env, second)).nudge_status == "sent"


async def test_rate_limit_covers_both_channels(env: Env, tmp_path: Path) -> None:
    _enable_apns(env, tmp_path)
    user = await _add_user(env)
    await _add_device(env, user, PHONE_A)
    base = datetime.now(UTC)
    first = await _insert_event(env, camera_id=5, ts=base)
    second = await _insert_event(env, camera_id=5, ts=base + timedelta(seconds=5))  # within 60s
    await env.worker()._process_pending()
    assert (await _event(env, first)).nudge_status == "sent"
    assert (await _event(env, second)).nudge_status == "suppressed"
    assert len(env.sent) == 1  # only the first, on Web Push
    assert [r.headers["apns-collapse-id"] for r in env.apns] == [f"e{first}"]  # and on APNs


async def test_rate_limit_counts_a_nudge_that_went_out_on_apns_only(
    env: Env, tmp_path: Path
) -> None:
    _enable_apns(env, tmp_path)
    user = await _add_user(env, endpoint=None)  # a phone and no browser
    await _add_device(env, user, PHONE_A)
    base = datetime.now(UTC)
    first = await _insert_event(env, camera_id=5, ts=base)
    second = await _insert_event(env, camera_id=5, ts=base + timedelta(seconds=5))
    await env.worker()._process_pending()
    assert (await _event(env, first)).nudge_status == "sent"
    assert (await _event(env, second)).nudge_status == "suppressed"
    assert len(env.apns) == 1


async def test_an_apns_retry_keeps_the_same_collapse_id(env: Env, tmp_path: Path) -> None:
    # A transient failure keeps the event pending. The retry carries the same collapse
    # id, so the phone never shows the same nudge two times.
    _enable_apns(env, tmp_path)
    user = await _add_user(env, endpoint=None)
    await _add_device(env, user, PHONE_A)
    event_id = await _insert_event(env)
    env.apns_statuses = [503]
    worker = env.worker()
    await worker._process_pending()
    assert (await _event(env, event_id)).nudge_status == "pending"
    await worker._process_pending()
    assert (await _event(env, event_id)).nudge_status == "sent"
    assert [r.headers["apns-collapse-id"] for r in env.apns] == [f"e{event_id}"] * 2
    assert await _device_tokens(env) == {PHONE_A}  # a transient failure keeps the row


async def test_a_device_of_a_revoked_token_is_skipped_and_deleted(env: Env, tmp_path: Path) -> None:
    # A PUT that races the revoke can leave a row for a revoked token. That phone gets no
    # nudge, and the worker deletes the row when it sees it.
    _enable_apns(env, tmp_path)
    user = await _add_user(env, endpoint=None)
    await _add_device(env, user, PHONE_A, revoked=True)
    await _add_device(env, user, PHONE_B)
    event_id = await _insert_event(env)
    await env.worker()._process_pending()
    assert _apns_paths(env) == [f"/3/device/{PHONE_B}"]
    assert await _device_tokens(env) == {PHONE_B}
    assert (await _event(env, event_id)).nudge_status == "sent"


async def test_a_nudge_past_its_expiry_is_not_sent_to_apns(env: Env, tmp_path: Path) -> None:
    # After downtime, old events are still pending. Apple would deliver an old nudge one
    # time, so a nudge more than 10 minutes old does not go to the phone. Web Push is as
    # before.
    _enable_apns(env, tmp_path)
    user = await _add_user(env)
    await _add_device(env, user, PHONE_A)
    now = datetime.now(UTC)
    old = await _insert_event(env, camera_id=1, ts=now - timedelta(minutes=11))
    recent = await _insert_event(env, camera_id=2, ts=now - timedelta(minutes=9))
    await env.worker()._process_pending()
    assert [r.headers["apns-collapse-id"] for r in env.apns] == [f"e{recent}"]
    assert [payload["event_id"] for _, payload in env.sent] == [old, recent]
    assert (await _event(env, old)).nudge_status == "sent"
    assert (await _event(env, recent)).nudge_status == "sent"


async def test_an_old_nudge_with_only_a_phone_is_suppressed(env: Env, tmp_path: Path) -> None:
    _enable_apns(env, tmp_path)
    env.settings.vapid_private_key = ""
    user = await _add_user(env, endpoint=None)
    await _add_device(env, user, PHONE_A)
    event_id = await _insert_event(env, ts=datetime.now(UTC) - timedelta(minutes=11))
    await env.worker()._process_pending()
    assert env.apns == []
    assert (await _event(env, event_id)).nudge_status == "suppressed"
    assert await _device_tokens(env) == {PHONE_A}


async def test_an_apns_error_does_not_send_web_push_again(env: Env, tmp_path: Path) -> None:
    # An error in the APNs send that is not an httpx error must stay in the sender. If it
    # got out, the event would stay pending and each pass would send Web Push again.
    _enable_apns(env, tmp_path)
    user = await _add_user(env)
    await _add_device(env, user, PHONE_A)
    event_id = await _insert_event(env)

    def broken(request: httpx.Request) -> httpx.Response:
        raise RuntimeError("not an httpx error")

    sender = ApnsSender(env.settings, transport=httpx.MockTransport(broken))
    worker = NudgeWorker(env.sessionmaker, env.settings, env.hub, apns=sender)
    await worker._process_pending()
    await worker._process_pending()
    assert len(env.sent) == 1
    assert (await _event(env, event_id)).nudge_status == "sent"
    assert await _device_tokens(env) == {PHONE_A}  # a transient failure keeps the row
