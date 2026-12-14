"""HLS relay for the Apple TV app: /cameras/{id}/hls/... -> go2rtc.

The relay forwards only the four resources an HLS session is made of, passes only the
query parameters go2rtc needs, and requires a signed-in household member, the same as the
WebRTC relay. Everything else must stay unreachable: go2rtc's API is unauthenticated.
"""

from __future__ import annotations

from collections.abc import AsyncIterator

import pytest
import pytest_asyncio
from sqlalchemy.ext.asyncio import async_sessionmaker, create_async_engine

from eeper.api.gateway import GatewayError
from eeper.api.main import app
from eeper.api.models import Camera
from eeper.api.routers.cameras import get_gateway
from tests.conftest import Harness

ADMIN_USER, ADMIN_PW = "admin", "correct horse battery staple"
PLAYLIST = "application/vnd.apple.mpegurl"


class _FakeGateway:
    """Records HLS fetches and answers with a configurable reply."""

    def __init__(self) -> None:
        self.calls: list[tuple[str, dict[str, str]]] = []
        self.reply: tuple[int, str, bytes] = (200, PLAYLIST, b"#EXTM3U\n")
        self.fail = False

    async def hls(self, path: str, params: dict[str, str]) -> tuple[int, str, bytes]:
        self.calls.append((path, params))
        if self.fail:
            raise GatewayError("gateway down")
        return self.reply


@pytest_asyncio.fixture
async def gw(api: Harness) -> AsyncIterator[_FakeGateway]:
    fake = _FakeGateway()
    app.dependency_overrides[get_gateway] = lambda: fake
    yield fake
    app.dependency_overrides.pop(get_gateway, None)


async def _add_camera(api: Harness, household: str = "default") -> int:
    engine = create_async_engine(api.settings.database_url)
    try:
        async with async_sessionmaker(engine, expire_on_commit=False)() as session:
            camera = Camera(
                name="crib",
                source_url="rtsp://cam:8554/cam",
                codec="h264",
                width=1280,
                height=720,
                household_id=household,
            )
            session.add(camera)
            await session.commit()
            return camera.id
    finally:
        await engine.dispose()


async def _setup(api: Harness) -> int:
    r = await api.client.post(
        "/api/v1/system/first-boot", json={"username": ADMIN_USER, "password": ADMIN_PW}
    )
    assert r.status_code == 201, r.text
    return await _add_camera(api)


async def test_master_playlist_relays_the_camera_stream_as_fmp4(
    api: Harness, gw: _FakeGateway
) -> None:
    cam = await _setup(api)
    r = await api.client.get(f"/api/v1/cameras/{cam}/hls/stream.m3u8?src=other&mp4=0")
    assert r.status_code == 200, r.text
    assert r.text == "#EXTM3U\n"
    assert r.headers["content-type"].startswith(PLAYLIST)
    assert r.headers["cache-control"] == "no-store"
    # The client's own query is ignored: the stream name comes from the camera row.
    assert gw.calls == [("stream.m3u8", {"src": f"cam{cam}", "mp4": ""})]


async def test_session_files_forward_only_id_and_n(api: Harness, gw: _FakeGateway) -> None:
    cam = await _setup(api)
    base = f"/api/v1/cameras/{cam}/hls"
    gw.reply = (200, "video/mp4", b"\x00\x00\x00\x18ftyp")
    for path, query, expected in [
        ("hls/playlist.m3u8", "id=Ab_9-z", {"id": "Ab_9-z"}),
        ("hls/init.mp4", "id=Ab_9-z&src=evil", {"id": "Ab_9-z"}),
        ("hls/segment.m4s", "id=Ab_9-z&n=17&src=evil&x=1", {"id": "Ab_9-z", "n": "17"}),
    ]:
        r = await api.client.get(f"{base}/{path}?{query}")
        assert r.status_code == 200, (path, r.text)
        assert gw.calls[-1] == (path, expected)
    assert r.content == b"\x00\x00\x00\x18ftyp"
    assert r.headers["content-type"] == "video/mp4"


async def test_other_paths_never_reach_go2rtc(api: Harness, gw: _FakeGateway) -> None:
    cam = await _setup(api)
    base = f"/api/v1/cameras/{cam}/hls"
    for path in [
        "streams",
        "exit",
        "restart",
        "stream.mp4",
        "frame.jpeg",
        "webrtc",
        "hls/segment.ts",
        "hls/playlist.m3u8x",
        "hls/hls/playlist.m3u8",
        "stream.m3u8/",
        "%2e%2e/streams",
        "hls%2f..%2fstreams",
    ]:
        r = await api.client.get(f"{base}/{path}?id=abc&src=cam1")
        assert r.status_code == 404, (path, r.status_code)
    assert gw.calls == []


async def test_session_files_need_a_valid_id(api: Harness, gw: _FakeGateway) -> None:
    cam = await _setup(api)
    base = f"/api/v1/cameras/{cam}/hls/hls"
    for query in [
        "",
        "n=1",
        "id=",
        "id=a%2Fb",
        "id=a%20b",
        f"id={'x' * 65}",
        "id=ok&n=-1",
        "id=ok&n=1e3",
    ]:
        r = await api.client.get(f"{base}/segment.m4s?{query}")
        assert r.status_code == 404, (query, r.status_code)
    assert gw.calls == []


async def test_requires_a_signed_in_member(api: Harness, gw: _FakeGateway) -> None:
    cam = await _setup(api)
    async with api.fresh() as anon:
        r = await anon.get(f"/api/v1/cameras/{cam}/hls/stream.m3u8")
        assert r.status_code == 401
        r = await anon.get(
            f"/api/v1/cameras/{cam}/hls/stream.m3u8",
            headers={"Authorization": "Bearer not-a-real-token"},
        )
        assert r.status_code == 401
    assert gw.calls == []


async def test_viewer_and_a_non_admin_token_can_watch(api: Harness, gw: _FakeGateway) -> None:
    cam = await _setup(api)
    created = await api.client.post(
        "/api/v1/users",
        json={"username": "grandpa", "password": "viewer-password-123", "role": "viewer"},
    )
    assert created.status_code == 201
    async with api.fresh() as viewer:
        login = await viewer.post(
            "/api/v1/auth/login", json={"username": "grandpa", "password": "viewer-password-123"}
        )
        assert login.status_code == 200
        assert (await viewer.get(f"/api/v1/cameras/{cam}/hls/stream.m3u8")).status_code == 200

    token = (
        await api.client.post("/api/v1/tokens", json={"name": "tv", "scopes": ["view"]})
    ).json()
    async with api.fresh() as tv:
        h = {"Authorization": f"Bearer {token['token']}"}
        assert (
            await tv.get(f"/api/v1/cameras/{cam}/hls/stream.m3u8", headers=h)
        ).status_code == 200
        # The same token is still refused on admin endpoints.
        assert (await tv.get("/api/v1/users", headers=h)).status_code == 403


async def test_unknown_or_other_household_camera_is_404(api: Harness, gw: _FakeGateway) -> None:
    await _setup(api)
    other = await _add_camera(api, household="someone-else")
    for cam in (999, other):
        r = await api.client.get(f"/api/v1/cameras/{cam}/hls/stream.m3u8")
        assert r.status_code == 404, (cam, r.status_code)
    assert gw.calls == []


async def test_missing_stream_is_503_and_expired_session_is_404(
    api: Harness, gw: _FakeGateway
) -> None:
    cam = await _setup(api)
    gw.reply = (404, "text/plain", b"stream not found")
    # Presence gating removed the stream (or the camera is offline): say it is unavailable.
    assert (await api.client.get(f"/api/v1/cameras/{cam}/hls/stream.m3u8")).status_code == 503
    # A session go2rtc already closed: 404, so the player starts over with a new session.
    r = await api.client.get(f"/api/v1/cameras/{cam}/hls/hls/segment.m4s?id=gone&n=3")
    assert r.status_code == 404


async def test_gateway_unreachable_is_503(api: Harness, gw: _FakeGateway) -> None:
    cam = await _setup(api)
    gw.fail = True
    assert (await api.client.get(f"/api/v1/cameras/{cam}/hls/stream.m3u8")).status_code == 503


async def test_offline_camera_empty_playlist_is_503(api: Harness, gw: _FakeGateway) -> None:
    # go2rtc answers 200 with an empty body when the stream exists but no source starts
    # (camera offline). That is "not available", not a playlist.
    cam = await _setup(api)
    gw.reply = (200, PLAYLIST, b"")
    assert (await api.client.get(f"/api/v1/cameras/{cam}/hls/stream.m3u8")).status_code == 503


def test_successful_hls_fetches_are_not_access_logged() -> None:
    import logging

    from eeper.api.main import _QuietHLSAccess

    def record(path: str, status: int) -> logging.LogRecord:
        # uvicorn's access record: (client, method, path, http version, status)
        return logging.LogRecord(
            "uvicorn.access",
            logging.INFO,
            "",
            0,
            '%s - "%s %s HTTP/%s" %d',
            ("100.1.2.3:1", "GET", path, "1.1", status),
            None,
        )

    quiet = _QuietHLSAccess()
    assert not quiet.filter(record("/api/v1/cameras/1/hls/hls/segment.m4s?id=a&n=1", 200))
    assert quiet.filter(record("/api/v1/cameras/1/hls/stream.m3u8", 503))  # failures stay
    assert quiet.filter(record("/api/v1/cameras", 200))  # everything else stays


async def test_placeholder_init_gets_the_cameras_own_parameter_sets(
    api: Harness, gw: _FakeGateway, monkeypatch: pytest.MonkeyPatch
) -> None:
    # go2rtc wrote its 128x96 placeholder SPS/PPS (the camera's SDP had none): the relay asks
    # the camera's source for the real ones, and the TV gets go2rtc's good init segment.
    from tests.test_hls_init import GOOD_INIT, PLACEHOLDER_INIT, PPS, SPS

    asked: list[str] = []

    async def describe(url: str, timeout: float) -> tuple[bytes, bytes] | None:
        asked.append(url)
        return SPS, PPS

    monkeypatch.setattr("eeper.api.routers.cameras.describe_parameter_sets", describe)
    cam = await _setup(api)
    base = f"/api/v1/cameras/{cam}/hls/hls"
    gw.reply = (200, "video/mp4", PLACEHOLDER_INIT)
    r = await api.client.get(f"{base}/init.mp4?id=abc")
    assert r.status_code == 200
    assert r.content == GOOD_INIT
    assert asked == ["rtsp://cam:8554/cam"]

    # Only the init segment is repaired, and a good one is left alone.
    r = await api.client.get(f"{base}/segment.m4s?id=abc&n=1")
    assert r.content == PLACEHOLDER_INIT
    gw.reply = (200, "video/mp4", GOOD_INIT)
    assert (await api.client.get(f"{base}/init.mp4?id=abc")).content == GOOD_INIT
    assert len(asked) == 1


async def test_placeholder_init_is_passed_on_when_the_camera_says_nothing(
    api: Harness, gw: _FakeGateway, monkeypatch: pytest.MonkeyPatch
) -> None:
    from tests.test_hls_init import PLACEHOLDER_INIT

    async def describe(url: str, timeout: float) -> tuple[bytes, bytes] | None:
        return None

    monkeypatch.setattr("eeper.api.routers.cameras.describe_parameter_sets", describe)
    cam = await _setup(api)
    gw.reply = (200, "video/mp4", PLACEHOLDER_INIT)
    r = await api.client.get(f"/api/v1/cameras/{cam}/hls/hls/init.mp4?id=abc")
    assert r.status_code == 200
    assert r.content == PLACEHOLDER_INIT
