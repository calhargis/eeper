"""Push device of the iPhone app: PUT and DELETE /push/device.

A row belongs to the API token that registered it. A token can change only its own row,
a cookie session has none (a browser uses Web Push), and revoking the token removes the
row. The "view" scope reaches these two routes and still nothing else that writes.
"""

from __future__ import annotations

from sqlalchemy import select
from sqlalchemy.ext.asyncio import async_sessionmaker, create_async_engine

from eeper.api.models import PushDevice
from tests.conftest import Harness

ADMIN_USER, ADMIN_PW = "admin", "correct horse battery staple"
URL = "/api/v1/push/device"
TOKEN_A = "0a" * 32
TOKEN_B = "0b" * 32


def _body(device_token: str = TOKEN_A, environment: str = "production") -> dict[str, str]:
    return {"platform": "apns", "device_token": device_token, "environment": environment}


async def _first_boot(api: Harness) -> None:
    r = await api.client.post(
        "/api/v1/system/first-boot", json={"username": ADMIN_USER, "password": ADMIN_PW}
    )
    assert r.status_code == 201, r.text


async def _view_token(api: Harness, name: str = "iphone") -> tuple[int, dict[str, str]]:
    """Mint a view token as the admin. Returns its id and the Bearer header."""
    r = await api.client.post("/api/v1/tokens", json={"name": name, "scopes": ["view"]})
    assert r.status_code == 201, r.text
    created = r.json()
    return created["id"], {"Authorization": f"Bearer {created['token']}"}


async def _rows(api: Harness) -> list[PushDevice]:
    engine = create_async_engine(api.settings.database_url)
    try:
        async with async_sessionmaker(engine, expire_on_commit=False)() as session:
            result = await session.execute(select(PushDevice).order_by(PushDevice.id))
            return list(result.scalars().all())
    finally:
        await engine.dispose()


async def test_view_token_registers_and_then_replaces_its_device(api: Harness) -> None:
    await _first_boot(api)
    token_id, h = await _view_token(api)
    admin_id = (await api.client.get("/api/v1/me")).json()["id"]
    async with api.fresh() as phone:
        r = await phone.put(URL, headers=h, json=_body(TOKEN_A, "development"))
        assert r.status_code == 200, r.text
        assert r.json() == {"delivery": "not_configured"}  # no APNs key is set
        (row,) = await _rows(api)
        assert (row.api_token_id, row.user_id) == (token_id, admin_id)
        assert (row.platform, row.device_token, row.environment) == (
            "apns",
            TOKEN_A,
            "development",
        )

        # The same token again: the row is replaced, not added to.
        r = await phone.put(URL, headers=h, json=_body(TOKEN_B.upper(), "production"))
        assert r.status_code == 200, r.text
        (replaced,) = await _rows(api)
        assert replaced.id == row.id
        assert replaced.created_at == row.created_at
        # Stored in lowercase, so one token has one stored form.
        assert (replaced.device_token, replaced.environment) == (TOKEN_B, "production")


async def test_delivery_is_ready_only_when_apns_is_fully_configured(api: Harness) -> None:
    await _first_boot(api)
    _, h = await _view_token(api)
    async with api.fresh() as phone:
        # A key path alone is not enough: the key id, the team id and the topic too.
        api.settings.apns_key_path = "/run/secrets/apns.p8"
        r = await phone.put(URL, headers=h, json=_body())
        assert r.status_code == 200, r.text
        assert r.json() == {"delivery": "not_configured"}

        api.settings.apns_key_id = "ABC123DEFG"
        api.settings.apns_team_id = "TEAM123456"
        r = await phone.put(URL, headers=h, json=_body())
        assert r.json() == {"delivery": "not_configured"}

        api.settings.apns_topic = "com.example.eeper"
        r = await phone.put(URL, headers=h, json=_body())
        assert r.status_code == 200, r.text
        assert r.json() == {"delivery": "ready"}


async def test_a_token_cannot_change_or_delete_another_tokens_device(api: Harness) -> None:
    await _first_boot(api)
    a_id, a = await _view_token(api, "iphone-a")
    b_id, b = await _view_token(api, "iphone-b")
    async with api.fresh() as phone:
        assert (await phone.put(URL, headers=a, json=_body(TOKEN_A))).status_code == 200

        # B's delete has nothing of its own to remove, and leaves A's row.
        assert (await phone.delete(URL, headers=b)).status_code == 204
        assert [(d.api_token_id, d.device_token) for d in await _rows(api)] == [(a_id, TOKEN_A)]

        # B's register makes B's own row. A's row keeps its device.
        assert (await phone.put(URL, headers=b, json=_body(TOKEN_B))).status_code == 200
        assert [(d.api_token_id, d.device_token) for d in await _rows(api)] == [
            (a_id, TOKEN_A),
            (b_id, TOKEN_B),
        ]

        # B's delete now removes only B's row.
        assert (await phone.delete(URL, headers=b)).status_code == 204
        assert [(d.api_token_id, d.device_token) for d in await _rows(api)] == [(a_id, TOKEN_A)]


async def test_cookie_session_is_refused(api: Harness) -> None:
    # A browser uses Web Push. It has no API token, so there is no row it could own.
    await _first_boot(api)
    r = await api.client.put(URL, json=_body())
    assert r.status_code == 403, r.text
    # Refused before the body is read, so a bad body is 403 too, not 422.
    assert (await api.client.put(URL, json={"platform": "fcm"})).status_code == 403
    assert (await api.client.delete(URL)).status_code == 403
    assert await _rows(api) == []


async def test_signed_out_caller_is_401(api: Harness) -> None:
    await _first_boot(api)
    async with api.fresh() as anon:
        assert (await anon.put(URL, json=_body())).status_code == 401
        assert (await anon.delete(URL)).status_code == 401
        h = {"Authorization": "Bearer not-a-real-token"}
        assert (await anon.put(URL, headers=h, json=_body())).status_code == 401
    assert await _rows(api) == []


async def test_bad_bodies_are_422(api: Harness) -> None:
    await _first_boot(api)
    _, h = await _view_token(api)
    bad: list[dict[str, object]] = [
        {**_body(), "device_token": ""},
        {**_body(), "device_token": "0a" * 31},  # too short
        {**_body(), "device_token": "0a" * 101},  # too long
        {**_body(), "device_token": "0a" * 32 + "0"},  # half a byte
        {**_body(), "device_token": "zz" * 32},  # not hex
        {**_body(), "device_token": " " + "0a" * 32},
        {**_body(), "device_token": "0a" * 32 + "\n"},
        {**_body(), "device_token": "0a" * 31 + "/x"},
        {**_body(), "device_token": 12345},
        {**_body(), "platform": "fcm"},
        {**_body(), "platform": "APNS"},
        {**_body(), "environment": "sandbox"},
        {**_body(), "environment": ""},
        {"platform": "apns", "device_token": TOKEN_A},
        {"platform": "apns", "environment": "production"},
        {"device_token": TOKEN_A, "environment": "production"},
        {},
    ]
    async with api.fresh() as phone:
        for body in bad:
            r = await phone.put(URL, headers=h, json=body)
            assert r.status_code == 422, (body, r.status_code, r.text)
        # The longest token Apple allows (100 bytes) is accepted.
        assert (await phone.put(URL, headers=h, json=_body("0a" * 100))).status_code == 200
    assert [d.device_token for d in await _rows(api)] == ["0a" * 100]


async def test_revoking_the_token_deletes_its_device(api: Harness) -> None:
    await _first_boot(api)
    a_id, a = await _view_token(api, "iphone-a")
    b_id, b = await _view_token(api, "iphone-b")
    async with api.fresh() as phone:
        assert (await phone.put(URL, headers=a, json=_body(TOKEN_A))).status_code == 200
        assert (await phone.put(URL, headers=b, json=_body(TOKEN_B))).status_code == 200

        assert (await api.client.delete(f"/api/v1/tokens/{a_id}")).status_code == 200

        # Only the revoked token's row is gone.
        assert [d.api_token_id for d in await _rows(api)] == [b_id]
        # The revoked token is signed out, so it cannot register again.
        assert (await phone.put(URL, headers=a, json=_body(TOKEN_A))).status_code == 401
        assert (await phone.delete(URL, headers=a)).status_code == 401
        assert (await phone.get("/api/v1/me", headers=a)).status_code == 401
        assert [d.api_token_id for d in await _rows(api)] == [b_id]


async def test_view_token_still_cannot_change_web_push_or_alert_settings(api: Harness) -> None:
    # The view scope gained exactly PUT and DELETE /push/device. It acts as the admin who
    # made it, so the admin's own Web Push subscriptions and alert settings stay closed.
    await _first_boot(api)
    _, h = await _view_token(api)
    refused: list[tuple[str, str, object]] = [
        (
            "POST",
            "/api/v1/users/me/push-subscriptions",
            {"endpoint": "https://push.example/x", "keys": {"p256dh": "x", "auth": "y"}},
        ),
        ("DELETE", "/api/v1/users/me/push-subscriptions?endpoint=https://push.example/x", None),
        ("PATCH", "/api/v1/users/me/notification-preferences", {"push_enabled": False}),
    ]
    async with api.fresh() as phone:
        for method, path, body in refused:
            r = await phone.request(method, path, headers=h, json=body)
            assert r.status_code == 403, (method, path, r.status_code, r.text)
        prefs = await phone.get("/api/v1/users/me/notification-preferences", headers=h)
        assert prefs.json()["push_enabled"] is True  # unchanged
    assert await _rows(api) == []


async def test_delete_is_idempotent(api: Harness) -> None:
    await _first_boot(api)
    _, h = await _view_token(api)
    async with api.fresh() as phone:
        # Nothing registered yet: still 204.
        r = await phone.delete(URL, headers=h)
        assert r.status_code == 204, r.text
        assert r.content == b""

        assert (await phone.put(URL, headers=h, json=_body())).status_code == 200
        assert len(await _rows(api)) == 1
        for _ in range(2):
            assert (await phone.delete(URL, headers=h)).status_code == 204
            assert await _rows(api) == []
