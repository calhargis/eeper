"""Repairing go2rtc's placeholder SPS/PPS in an HLS init segment (eeper.api.hls_init).

The two init segments in tests/data come from the eeper Pi's go2rtc 1.9.14, for the same
camera stream: one built from an SDP without sprop-parameter-sets (placeholder, 128x96),
one from an SDP with them. The repair must turn the first into the second, byte for byte.
"""

from __future__ import annotations

import asyncio
import base64
from pathlib import Path

import pytest

from eeper.api.hls_init import (
    avc_config,
    describe_parameter_sets,
    has_placeholder,
    replace_parameter_sets,
    sdp_parameter_sets,
    sps_size,
)

DATA = Path(__file__).parent / "data"
PLACEHOLDER_INIT = (DATA / "go2rtc_init_placeholder.mp4").read_bytes()
GOOD_INIT = (DATA / "go2rtc_init_good.mp4").read_bytes()
SPROP = "J0KAKZWgHgCJ+WEAAAMAAQAAAwAe4sAALcbAAHc173uAeJE1,KM4CXIA="
SPS = base64.b64decode(SPROP.split(",")[0])
PPS = base64.b64decode(SPROP.split(",")[1])
SDP = (
    "v=0\r\no=- 0 0 IN IP4 127.0.0.1\r\ns=Stream\r\nt=0 0\r\n"
    "m=video 0 RTP/AVP 96\r\na=control:trackID=0\r\na=rtpmap:96 H264/90000\r\n"
    f"a=fmtp:96 packetization-mode=1; profile-level-id=428029; sprop-parameter-sets={SPROP}\r\n"
)


def test_the_placeholder_is_recognised_only_in_the_placeholder_init() -> None:
    assert has_placeholder(PLACEHOLDER_INIT)
    assert not has_placeholder(GOOD_INIT)


def test_replacing_the_placeholder_gives_go2rtcs_own_init() -> None:
    assert replace_parameter_sets(PLACEHOLDER_INIT, SPS, PPS) == GOOD_INIT


def test_replacing_again_changes_nothing() -> None:
    assert replace_parameter_sets(GOOD_INIT, SPS, PPS) == GOOD_INIT


def test_picture_size_from_the_sps() -> None:
    assert sps_size(SPS) == (1920, 1080)  # cropped from 1088
    assert sps_size(bytes.fromhex("6742000af841a2")) == (128, 96)  # go2rtc's placeholder


def test_avc_config_matches_go2rtc() -> None:
    assert avc_config(bytes.fromhex("6742000af841a2"), bytes.fromhex("68ce3880")) == bytes.fromhex(
        "0142000affe100076742000af841a201000468ce3880"
    )


@pytest.mark.parametrize(
    ("init", "sps", "pps"),
    [
        (b"", SPS, PPS),  # no H.264 track
        (PLACEHOLDER_INIT[:-5], SPS, PPS),  # truncated box
        (PLACEHOLDER_INIT, PPS, PPS),  # not an SPS
        (PLACEHOLDER_INIT, SPS[:6], PPS),  # SPS ends early
        (PLACEHOLDER_INIT, SPS, b""),  # no PPS
    ],
)
def test_unreadable_input_raises_value_error(init: bytes, sps: bytes, pps: bytes) -> None:
    with pytest.raises(ValueError):
        replace_parameter_sets(init, sps, pps)


def test_parameter_sets_from_the_sdp() -> None:
    assert sdp_parameter_sets(SDP) == (SPS, PPS)
    # Unpadded base64, extra parameters after the sets, PPS first.
    unpadded = SDP.replace(SPROP, "KM4CXIA," + SPROP.split(",")[0].rstrip("=")) + ";x=1"
    assert sdp_parameter_sets(unpadded) == (SPS, PPS)
    assert sdp_parameter_sets("m=video 0 RTP/AVP 96\r\na=fmtp:96 packetization-mode=1\r\n") is None


async def _rtsp_server(answer: bytes) -> tuple[asyncio.Server, list[bytes]]:
    requests: list[bytes] = []

    async def handle(reader: asyncio.StreamReader, writer: asyncio.StreamWriter) -> None:
        requests.append(await reader.readuntil(b"\r\n\r\n"))
        writer.write(answer)
        await writer.drain()
        writer.close()

    server = await asyncio.start_server(handle, "127.0.0.1", 0)
    return server, requests


def _port(server: asyncio.Server) -> int:
    port: int = server.sockets[0].getsockname()[1]
    return port


async def test_describe_reads_the_sets_and_sends_no_credentials() -> None:
    body = SDP.encode()
    server, requests = await _rtsp_server(
        b"RTSP/1.0 200 OK\r\nCSeq: 1\r\nContent-Type: application/sdp\r\n"
        + f"Content-Length: {len(body)}\r\n\r\n".encode()
        + body
    )
    port = _port(server)
    async with server:
        url = f"rtsp://user:secret@127.0.0.1:{port}/cam"
        assert await describe_parameter_sets(url, 2) == (SPS, PPS)
    assert requests[0].startswith(f"DESCRIBE rtsp://127.0.0.1:{port}/cam RTSP/1.0\r\n".encode())
    assert b"secret" not in requests[0]


async def test_describe_gives_up_on_refusal_silence_or_a_bad_url() -> None:
    server, _ = await _rtsp_server(b"RTSP/1.0 401 Unauthorized\r\nCSeq: 1\r\n\r\n")
    async with server:
        assert await describe_parameter_sets(f"rtsp://127.0.0.1:{_port(server)}/cam", 2) is None

    async def silent(reader: asyncio.StreamReader, writer: asyncio.StreamWriter) -> None:
        # Never answers; closes once the client gave up (on Python 3.12 the server's
        # wait_closed waits for every open connection).
        await reader.read()
        writer.close()

    quiet = await asyncio.start_server(silent, "127.0.0.1", 0)
    async with quiet:
        assert await describe_parameter_sets(f"rtsp://127.0.0.1:{_port(quiet)}/cam", 0.2) is None

    closed = await asyncio.start_server(silent, "127.0.0.1", 0)
    port = _port(closed)
    closed.close()
    await closed.wait_closed()
    assert await describe_parameter_sets(f"rtsp://127.0.0.1:{port}/cam", 1) is None
    assert await describe_parameter_sets("http://127.0.0.1/cam", 1) is None
    assert await describe_parameter_sets("rtsp://127.0.0.1:99999/cam", 1) is None
