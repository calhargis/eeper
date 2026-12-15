"""APNs sending for the iPhone app: nudges go from this server straight to Apple.

The household uses its own Apple developer account and its own signing key (.p8), so
APNs is optional. It is off until all four ``apns_*`` settings are set. Apple can read
the whole request. It sees the fixed nudge copy from ``push_service.nudge_copy``, the
event type, the event id, the time, the device token, the topic, the team id and key id
of the developer account, and the IP address of the home. The payload has no camera
name, no clip and no picture. Delivery policy (the push toggle, quiet hours, the
per-camera rate limit and the age limit) stays in the nudge worker.
"""

from __future__ import annotations

import logging
import time
from collections.abc import Callable
from datetime import timedelta
from pathlib import Path

import httpx
import jwt

from eeper.api import push_service
from eeper.api.config import Settings
from eeper.api.models import Event, PushDevice

_log = logging.getLogger("eeper.api.apns_service")

_PRODUCTION = "https://api.push.apple.com"
# A device token from a development build only works on the sandbox host.
_SANDBOX = "https://api.sandbox.push.apple.com"
# Apple accepts a provider token for one hour, and refuses a server that makes a new one
# more often than every 20 minutes. So one token is used for 50 minutes.
_TOKEN_SECONDS = 50 * 60
# A nudge is about now. After this time Apple does not keep it for a phone that is off.
# But Apple still tries one time to deliver a nudge that is already past this time, so
# the nudge worker does not send one that old.
EXPIRES_AFTER = timedelta(minutes=10)
# Apple's reasons that mean the device token will not work again.
_GONE_REASONS = frozenset({"BadDeviceToken", "Unregistered"})


def is_configured(settings: Settings) -> bool:
    """Whether all four APNs settings are set. An empty key path turns APNs off."""
    return bool(
        settings.apns_key_path
        and settings.apns_key_id
        and settings.apns_team_id
        and settings.apns_topic
    )


def _reason(response: httpx.Response) -> str:
    """The ``reason`` Apple gives in the body of an error answer, or ``""``."""
    try:
        body = response.json()
    except ValueError:
        return ""
    return str(body.get("reason", "")) if isinstance(body, dict) else ""


class ApnsSender:
    """Sends nudges to APNs. The nudge worker keeps one, so the HTTP/2 client and the
    provider token are used again between sends."""

    def __init__(
        self,
        settings: Settings,
        *,
        transport: httpx.AsyncBaseTransport | None = None,
        clock: Callable[[], float] = time.time,
    ) -> None:
        self._settings = settings
        self._transport = transport  # tests pass a mock transport: no network
        self._clock = clock
        self._client: httpx.AsyncClient | None = None
        self._token: str | None = None
        self._token_at = 0.0
        self._key_error_logged = False

    async def aclose(self) -> None:
        """Close the HTTP/2 client (on shutdown)."""
        if self._client is not None:
            await self._client.aclose()
            self._client = None

    def available(self) -> bool:
        """Whether a send can be tried now: APNs is configured and the key signs a token.
        A missing or unreadable key turns APNs off. It never raises."""
        return is_configured(self._settings) and self._provider_token() is not None

    def _provider_token(self) -> str | None:
        """The ES256 token that signs each request, made again after 50 minutes. The key
        is read from disk only when a token is made. ``None`` when the key cannot be
        used: that is logged one time, not for every nudge."""
        now = self._clock()
        if self._token is not None and now - self._token_at < _TOKEN_SECONDS:
            return self._token
        self._token = None
        try:
            key = Path(self._settings.apns_key_path).read_text(encoding="ascii")
            token = jwt.encode(
                {"iss": self._settings.apns_team_id, "iat": int(now)},
                key,
                algorithm="ES256",
                headers={"kid": self._settings.apns_key_id},
            )
        except Exception as exc:  # noqa: BLE001 — a bad key turns APNs off, never the worker
            if not self._key_error_logged:
                self._key_error_logged = True
                _log.warning(
                    "APNs is off: cannot use the signing key at %s (%s)",
                    self._settings.apns_key_path,
                    type(exc).__name__,
                )
            return None
        self._key_error_logged = False
        self._token, self._token_at = token, now
        return token

    async def send_nudge(self, device: PushDevice, ev: Event) -> str:
        """Send the nudge for one event to one device. Returns ``"sent"`` | ``"gone"``
        (Apple says the device token is dead: delete the row) | ``"failed"`` (transient:
        retry). The collapse id is the event id, so a retried nudge replaces the first
        one on the phone and never shows two."""
        token = self._provider_token()
        if token is None:
            return "failed"
        title, body = push_service.nudge_copy(ev.type)  # the only source of the copy
        payload = {
            "aps": {
                "alert": {"title": title, "body": body},
                "sound": "default",
                "thread-id": "nudges",
                # Time-sensitive: it can show during a Focus. Never "critical".
                "interruption-level": "time-sensitive",
            },
            "event_id": ev.id,
            "type": ev.type,
        }
        headers = {
            "authorization": f"bearer {token}",
            "apns-topic": self._settings.apns_topic,
            "apns-push-type": "alert",
            "apns-priority": "10",
            "apns-collapse-id": f"e{ev.id}",
            "apns-expiration": str(int((ev.ts + EXPIRES_AFTER).timestamp())),
        }
        host = _SANDBOX if device.environment == "development" else _PRODUCTION
        try:
            if self._client is None:
                self._client = httpx.AsyncClient(http2=True, timeout=10, transport=self._transport)
            response = await self._client.post(
                f"{host}/3/device/{device.device_token}", headers=headers, json=payload
            )
        except Exception as exc:  # noqa: BLE001 — a failed send is retried, never raised
            _log.warning("apns send to device %s failed (%s)", device.id, type(exc).__name__)
            return "failed"
        if response.status_code == 200:
            return "sent"
        reason = _reason(response)
        if response.status_code == 410 or reason in _GONE_REASONS:
            return "gone"
        if reason == "ExpiredProviderToken":
            self._token = None  # sign a new one for the retry
        _log.warning(
            "apns send to device %s failed (%s %s)", device.id, response.status_code, reason
        )
        return "failed"
