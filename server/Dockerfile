# eeper api (FastAPI) — multi-stage, non-root, read-only-rootfs friendly.
# Base pinned to a CRITICAL-clean digest; Renovate keeps it fresh.

# ─── deps ──────────────────────────────────────────────────────────────────
# Third-party dependencies only, in their own stage. This stage reads nothing but
# pyproject.toml, so a code-only change reuses it from the build cache. Before this split,
# every code change reinstalled every package: 6+ minutes of an update on a Pi 4.
FROM python:3.12-slim-bookworm@sha256:8a7e7cc04fd3e2bd787f7f24e22d5d119aa590d429b50c95dfe12b3abe52f48b AS deps
ENV PIP_DISABLE_PIP_VERSION_CHECK=1 \
    PIP_NO_CACHE_DIR=1 \
    PATH="/opt/venv/bin:$PATH"
WORKDIR /src
RUN python -m venv /opt/venv
# Cache-bust for the dependency layer. Because this layer is cached, dependencies no longer
# re-resolve on every code change, so a security release of a dependency (within the ranges
# in pyproject.toml) arrives only when this layer rebuilds. Bump this date to force that.
ARG PIP_DEPS_EPOCH=2026-12-11
COPY pyproject.toml ./
RUN echo "pip deps epoch ${PIP_DEPS_EPOCH}" \
  && python -c "import tomllib; print('\n'.join(tomllib.load(open('pyproject.toml', 'rb'))['project']['dependencies']))" > requirements.txt \
  && pip install -r requirements.txt

# ─── build ─────────────────────────────────────────────────────────────────
# The eeper package itself, on top of the cached dependencies. Its installed files are
# staged on their own so the runtime image copies a few hundred KB instead of the venv.
FROM deps AS build
COPY README.md ./
COPY eeper ./eeper
RUN pip install --no-deps . \
  && mkdir /stage \
  && cp -a /opt/venv/lib/python3.12/site-packages/eeper \
           /opt/venv/lib/python3.12/site-packages/eeper-*.dist-info /stage/

# ─── runtime ───────────────────────────────────────────────────────────────
FROM python:3.12-slim-bookworm@sha256:8a7e7cc04fd3e2bd787f7f24e22d5d119aa590d429b50c95dfe12b3abe52f48b AS runtime
ENV PYTHONUNBUFFERED=1 \
    PYTHONDONTWRITEBYTECODE=1 \
    PATH="/opt/venv/bin:$PATH" \
    HOME=/tmp \
    TMPDIR=/tmp
# Cache-bust for the apt layer: bump this date when a base package gets a CVE fix but
# the pinned base digest hasn't rotated, so the gha build cache rebuilds this layer and
# pulls the patched package instead of reusing a stale one (e.g. libgbm1 CVE-2026-40393,
# fixed in +deb12u2, reached via a fresh apt on the same base).
ARG APT_SECURITY_EPOCH=2026-07-12
# ffprobe validates camera streams against the RTSP contract (codec + resolution).
RUN echo "apt security epoch ${APT_SECURITY_EPOCH}" \
  && apt-get update \
  && apt-get install -y --no-install-recommends ffmpeg \
  && rm -rf /var/lib/apt/lists/* \
  && groupadd --system app && useradd --system --gid app --uid 10001 app \
  # Own /media in the image so a fresh media-data named volume inherits 10001
  # ownership on first mount (same pattern the db uses for PGDATA), letting the
  # non-root recorder/api write segments + clips under a read-only rootfs.
  && mkdir -p /media/rec /media/clips \
  && chown -R app:app /media
# The dependency venv first: this layer is reused from cache when only code changed.
# Then just the eeper package. (python3.12 matches the pinned base image above.)
COPY --from=deps /opt/venv /opt/venv
COPY --from=build /stage/ /opt/venv/lib/python3.12/site-packages/
USER app
EXPOSE 8000
HEALTHCHECK --interval=30s --timeout=3s --start-period=20s --retries=5 \
  CMD ["python", "-c", "import urllib.request,sys; sys.exit(0 if urllib.request.urlopen('http://127.0.0.1:8000/api/v1/health').status==200 else 1)"]
CMD ["uvicorn", "eeper.api.main:app", "--host", "0.0.0.0", "--port", "8000"]
