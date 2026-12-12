# Synthetic sensor fleet (test harness). Non-root, read-only-rootfs friendly.
FROM python:3.12-slim-bookworm@sha256:44cf1793efa7c7a476bb0f2cff81443f4a072c90c1cb127e2924933daa3e8c64
ENV PYTHONUNBUFFERED=1 \
    PYTHONDONTWRITEBYTECODE=1 \
    PIP_NO_CACHE_DIR=1 \
    PIP_DISABLE_PIP_VERSION_CHECK=1
RUN pip install "paho-mqtt>=2.1,<3.0" \
  && groupadd --system app && useradd --system --gid app --uid 10001 app
COPY publish.py /app/publish.py
USER app
CMD ["python", "/app/publish.py"]
