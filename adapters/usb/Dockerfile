# eeper USB (V4L2) camera adapter. Reads a UVC webcam (or, in CI, a synthetic
# lavfi source) and serves a contract-conformant H.264 RTSP stream the gateway
# pulls. mediamtx is the RTSP listener; ffmpeg (launched via runOnInit) is the
# encoder. Multi-arch (amd64 + arm64). Base images pinned by digest (Renovate).

# ── fetch mediamtx (throwaway stage; keeps curl/tar out of the runtime layer) ──
FROM debian:bookworm-slim@sha256:e67eeead736ff7bbe258ef088bff683635c561b1fcfefad0806c1df4ab49ce0e AS fetch
ARG TARGETARCH
ARG MEDIAMTX_VERSION=1.21.4
RUN apt-get update \
 && apt-get install -y --no-install-recommends ca-certificates curl \
 && case "$TARGETARCH" in \
      amd64) sha=be0c05d9c8af8338116977e7f1c3fcb409fbf882075e5ab075cf8baad76a59d2 ;; \
      arm64) sha=47784081da54c0608ea4dc359f5cfb19880209434769c532b3ed3a67ea99c29d ;; \
      *) echo "unsupported TARGETARCH: $TARGETARCH" >&2; exit 1 ;; \
    esac \
 && url="https://github.com/bluenviron/mediamtx/releases/download/v${MEDIAMTX_VERSION}/mediamtx_v${MEDIAMTX_VERSION}_linux_${TARGETARCH}.tar.gz" \
 && curl -fsSL "$url" -o /tmp/mediamtx.tgz \
 && echo "${sha}  /tmp/mediamtx.tgz" | sha256sum -c - \
 && tar -xzf /tmp/mediamtx.tgz -C /usr/local/bin mediamtx

# ── runtime ───────────────────────────────────────────────────────────────────
FROM debian:bookworm-slim@sha256:e67eeead736ff7bbe258ef088bff683635c561b1fcfefad0806c1df4ab49ce0e
# Cache-bust for the apt layer: bump this date when a base package gets a CVE fix but
# the pinned base digest hasn't rotated, so the gha build cache rebuilds this layer and
# pulls the patched package instead of reusing a stale one (e.g. libgbm1 CVE-2026-40393,
# fixed in +deb12u2, reached via a fresh apt on the same base).
ARG APT_SECURITY_EPOCH=2026-07-12
RUN echo "apt security epoch ${APT_SECURITY_EPOCH}" \
 && apt-get update \
 && apt-get install -y --no-install-recommends ffmpeg \
 && rm -rf /var/lib/apt/lists/* \
 && groupadd --system app && useradd --system --gid app --uid 10001 app
COPY --from=fetch /usr/local/bin/mediamtx /usr/local/bin/mediamtx
COPY entrypoint.sh /usr/local/bin/entrypoint.sh
RUN chmod 0555 /usr/local/bin/entrypoint.sh
USER 10001
EXPOSE 8554
ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
