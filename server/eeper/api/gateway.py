"""Thin async client for the go2rtc media gateway's REST API.

Streams are registered dynamically here; go2rtc re-serves them over internal RTSP
and answers WebRTC offers. The gateway is internal-only, so clients reach WebRTC
signaling only through the api relay that calls :meth:`webrtc_answer`.
"""

from __future__ import annotations

import httpx


class GatewayError(Exception):
    """The media gateway could not satisfy the request."""


class Go2rtcClient:
    def __init__(self, base_url: str, timeout_seconds: float = 10.0) -> None:
        self._base = base_url.rstrip("/")
        self._timeout = timeout_seconds
        self._hls_client: httpx.AsyncClient | None = None

    async def aclose(self) -> None:
        """Close the pooled HLS client (on shutdown)."""
        if self._hls_client is not None:
            await self._hls_client.aclose()
            self._hls_client = None

    async def add_stream(self, name: str, sources: list[str]) -> None:
        """Register a stream with its source list in ONE PUT. go2rtc's PUT
        /api/streams REPLACES the source list with every ``src`` param in the
        request, so all sources must be sent together (httpx serializes a list as
        repeated ``src=``). We register the raw RTSP source plus an on-demand
        ffmpeg source that transcodes audio to Opus for WebRTC (AAC isn't a WebRTC
        audio codec); the raw source still serves H.264 + AAC over RTSP."""
        try:
            async with httpx.AsyncClient(timeout=self._timeout) as client:
                response = await client.put(
                    f"{self._base}/api/streams", params={"name": name, "src": sources}
                )
                response.raise_for_status()
        except httpx.HTTPError as exc:
            raise GatewayError(f"failed to register stream {name!r}") from exc

    async def remove_stream(self, name: str) -> None:
        try:
            async with httpx.AsyncClient(timeout=self._timeout) as client:
                response = await client.delete(f"{self._base}/api/streams", params={"src": name})
                if response.status_code not in (200, 404):
                    response.raise_for_status()
        except httpx.HTTPError as exc:
            raise GatewayError(f"failed to remove stream {name!r}") from exc

    async def registered_streams(self) -> dict[str, list[str]]:
        """Every stream go2rtc has, with its source URLs. go2rtc reports each source exactly
        as it was registered (checked against go2rtc 1.9), so the camera monitor can tell
        when a stream's source list is out of date."""
        try:
            async with httpx.AsyncClient(timeout=self._timeout) as client:
                response = await client.get(f"{self._base}/api/streams")
                response.raise_for_status()
                data = response.json()
        except httpx.HTTPError as exc:
            raise GatewayError("failed to list streams") from exc
        if not isinstance(data, dict):
            return {}
        streams: dict[str, list[str]] = {}
        for name, stream in data.items():
            producers = stream.get("producers") if isinstance(stream, dict) else None
            streams[name] = [str(p.get("url", "")) for p in producers or [] if isinstance(p, dict)]
        return streams

    async def hls(self, path: str, params: dict[str, str]) -> tuple[int, str, bytes]:
        """Fetch one HLS resource from go2rtc: a playlist, the init segment or a media
        segment. Returns (status, content type, body). A go2rtc 404 (unknown stream, or an
        HLS session that expired) comes back as data, not as an error, so the caller can
        pass it on to the player."""
        # One pooled client for HLS. A TV fetches a playlist and a segment about every half
        # second for as long as it plays; a new client per request would also build a new
        # TLS context each time, on the event loop.
        if self._hls_client is None:
            self._hls_client = httpx.AsyncClient(timeout=self._timeout + 5)
        try:
            response = await self._hls_client.get(f"{self._base}/api/{path}", params=params)
        except httpx.HTTPError as exc:
            raise GatewayError(f"HLS request {path!r} failed") from exc
        content_type = response.headers.get("content-type", "application/octet-stream")
        return response.status_code, content_type, response.content

    async def webrtc_answer(self, name: str, offer_sdp: str) -> str:
        """Relay a WebRTC SDP offer to go2rtc and return its SDP answer."""
        try:
            async with httpx.AsyncClient(timeout=self._timeout + 5) as client:
                response = await client.post(
                    f"{self._base}/api/webrtc",
                    params={"src": name},
                    content=offer_sdp,
                    headers={"Content-Type": "application/sdp"},
                )
                response.raise_for_status()
                return response.text
        except httpx.HTTPError as exc:
            raise GatewayError(f"stream {name!r} is not available") from exc
