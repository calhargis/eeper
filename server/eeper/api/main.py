"""FastAPI application entrypoint.

All routes live under ``/api/v1`` (the versioned seam from the Master Plan). The
edge Caddy proxy forwards ``/api/*`` here and terminates TLS; this service never
faces the network directly.
"""

from __future__ import annotations

import logging
import os
from collections.abc import AsyncIterator
from contextlib import asynccontextmanager

from fastapi import APIRouter, FastAPI

from eeper import __version__
from eeper.api.camera_monitor import CameraMonitor
from eeper.api.config import get_settings
from eeper.api.db import create_schema_and_hypertables, get_sessionmaker
from eeper.api.event_hub import EventHub
from eeper.api.fusion_worker import FusionWorker
from eeper.api.gateway import Go2rtcClient
from eeper.api.ingestion import SensorIngestor
from eeper.api.nudge_worker import NudgeWorker
from eeper.api.pulseox_ingestion import PulseOxIngestor
from eeper.api.routers import (
    account,
    audio,
    auth,
    cameras,
    clips,
    devices,
    events,
    fusion,
    pulseox,
    recording,
    streaming,
    system,
    thermal,
    tokens,
    trends,
    users,
)
from eeper.api.thermal_ingestion import ThermalIngestor
from eeper.api.thermal_relay import ThermalGridHub, ThermalGridRelay


def _configure_logging() -> None:
    """Give the API's application logs a home. Unlike the worker entrypoints, the API runs
    under uvicorn, which leaves the root logger at WARNING — so app ``INFO`` logs (e.g. the
    auth-audit lines) would never reach ``docker logs``. Attach a stderr handler at INFO to
    the ``eeper`` namespace only, leaving uvicorn's own access/error loggers untouched.
    Idempotent, so repeated imports/reloads don't stack handlers."""
    log = logging.getLogger("eeper")
    if not log.handlers:
        handler = logging.StreamHandler()
        handler.setFormatter(logging.Formatter("%(asctime)s %(levelname)s %(name)s %(message)s"))
        log.addHandler(handler)
        log.setLevel(logging.INFO)
        log.propagate = False


class _QuietHLSAccess(logging.Filter):
    """Keep successful HLS fetches out of the access log. An Apple TV playing a camera
    fetches a playlist or a segment about three times a second, all night: logged, that is
    tens of megabytes a day in `docker logs`, which compose does not rotate, and it buries
    everything else. Failed HLS requests are still logged."""

    def filter(self, record: logging.LogRecord) -> bool:
        args = record.args
        if isinstance(args, tuple) and len(args) >= 5:
            path, status = args[2], args[4]
            if isinstance(path, str) and "/hls/" in path and status in (200, "200"):
                return False
        return True


_configure_logging()
_access_log = logging.getLogger("uvicorn.access")
if not any(isinstance(f, _QuietHLSAccess) for f in _access_log.filters):
    _access_log.addFilter(_QuietHLSAccess())


@asynccontextmanager
async def lifespan(app: FastAPI) -> AsyncIterator[None]:
    await create_schema_and_hypertables()
    settings = get_settings()
    gateway = Go2rtcClient(settings.go2rtc_url)
    monitor = CameraMonitor(gateway, get_sessionmaker(), settings)
    hub = EventHub()
    worker = NudgeWorker(get_sessionmaker(), settings, hub)
    ingestor = SensorIngestor(get_sessionmaker(), settings)  # M3.1: MQTT sensor readings
    fusion = FusionWorker(get_sessionmaker(), settings)  # M3.3: sleep/wake + distress fusion
    pulseox = PulseOxIngestor(get_sessionmaker(), settings)  # M4.2: quality-gated pulse-ox
    thermal = ThermalIngestor(get_sessionmaker(), settings)  # M6.1: thermal features
    thermal_grid_hub = ThermalGridHub()  # M8.2: live grid fan-out to the Thermal view
    thermal_relay = ThermalGridRelay(thermal_grid_hub, settings)
    app.state.thermal_grid_hub = thermal_grid_hub  # the /ws/thermal endpoint registers here
    app.state.thermal_relay = thermal_relay
    app.state.gateway = gateway
    app.state.monitor = monitor
    app.state.hub = hub  # the /ws/events endpoint registers clients here
    app.state.worker = worker
    app.state.ingestor = ingestor
    app.state.fusion = fusion
    app.state.pulseox = pulseox  # the /pulseox/health endpoint reads its discard stats
    app.state.thermal = thermal
    await monitor.start()  # reconcile go2rtc + begin the health/keep-warm loop
    # Live-monitor lite (EEPER_LITE, for a Pi 3 / 1GB) keeps only the camera + mic monitor
    # above; the insight/nudge/sensor/fusion/pulse-ox/thermal workers below are skipped.
    if not settings.lite:
        await worker.start()  # LISTEN/NOTIFY + reconciliation poll for nudge delivery
        await ingestor.start()  # subscribe eeper/dev/# -> validate -> sensor_readings
        await fusion.start()  # per-epoch fuse of every extractor -> fused_states transitions
        await pulseox.start()  # subscribe eeper/dev/+/pulseox -> quality-gate -> pulseox_readings
        await thermal.start()  # subscribe eeper/dev/+/thermal_features -> thermal_features
        await thermal_relay.start()  # subscribe eeper/dev/+/thermal grid -> live heatmap fan-out
    try:
        yield
    finally:
        if not settings.lite:  # mirror the start guard — only stop what we started
            await thermal_relay.stop()
            await thermal.stop()
            await pulseox.stop()
            await fusion.stop()
            await ingestor.stop()
            await worker.stop()
        await monitor.stop()
        await gateway.aclose()


app = FastAPI(
    title="eeper API",
    version=__version__,
    lifespan=lifespan,
    # Interactive docs are off by default (nothing extra exposed); the versioned
    # OpenAPI schema is still published for integrators.
    docs_url=None,
    redoc_url=None,
    openapi_url="/api/v1/openapi.json",
)

v1 = APIRouter(prefix="/api/v1")


@v1.get("/health", tags=["system"])
async def health() -> dict[str, str]:
    """Unauthenticated liveness probe (used by the container healthcheck)."""
    return {"status": "ok", "version": __version__}


# Always available (login + camera + room audio — the live-monitor lite surface).
v1.include_router(system.router)
v1.include_router(auth.router)
v1.include_router(account.router)
v1.include_router(users.router)
v1.include_router(tokens.router)
v1.include_router(cameras.router)
v1.include_router(audio.router)

# Live-monitor lite (EEPER_LITE) omits the routers below: they read tables/aggregates it
# doesn't create (trends_nightly, fused_states, pulseox_readings, thermal_features) or drive
# workers it doesn't run (nudge/events, MQTT device pairing, the recorder). Registering them
# in lite would 500 on the first query; the web app hides their nav via the `lite` flag on
# /system/status. Read the flag straight from the env here — this runs at import, and
# get_settings() would force the DB/secret settings just to import the app.
_LITE = os.getenv("EEPER_LITE", "").strip().lower() in {"1", "true", "yes", "on", "t", "y"}
if not _LITE:
    v1.include_router(clips.router)
    v1.include_router(devices.router)
    v1.include_router(events.router)
    v1.include_router(fusion.router)
    v1.include_router(trends.router)
    v1.include_router(pulseox.router)
    v1.include_router(recording.router)
    v1.include_router(streaming.router)
    v1.include_router(thermal.router)

app.include_router(v1)
