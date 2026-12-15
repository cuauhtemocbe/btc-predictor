# ============================================================================
# Stage 1: Base - Common dependencies for all services
# ============================================================================
FROM python:3.13.18-slim-trixie@sha256:e48f59cdba69a3cbd9ed2cf0f348d90d45a8d350d98134cf1070bc106ee9ed90 AS base

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    PYTHONPATH=/app:/app/workers \
    POETRY_VERSION=2.4.1 \
    POETRY_HOME=/opt/poetry \
    POETRY_VIRTUALENVS_CREATE=false

# Patch zlib, libzstd, openssl and glibc until the pinned base digest ships the fixes:
# the base has zlib1g 1:1.3.dfsg+really1.3.1-1+b1 (CVE-2026-76844, CVE-2026-85091,
# fixed in +deb13u1), libzstd1 1.5.7+dfsg-1 (CVE-2026-124851, fixed in +deb13u1),
# libssl3t64, openssl and openssl-provider-legacy 3.5.7-1~deb13u3
# (CVE-2026-107494, CVE-2026-124709, fixed in openssl 3.5.10-1~deb13u1)
# and libc6 and libc-bin 2.41-12+deb13u5 (CVE-2026-136270, fixed in
# 2.41-12+deb13u6).
# Remove this step after bumping the digest to an image that already includes
# the fixes.
RUN apt-get update && \
    apt-get install -y --no-install-recommends --only-upgrade zlib1g libzstd1 libssl3t64 openssl openssl-provider-legacy libc6 libc-bin && \
    rm -rf /var/lib/apt/lists/*

# Upgrade pip and install Poetry
RUN pip install --no-cache-dir --upgrade pip==26.2.2 && \
    pip install --no-cache-dir poetry==$POETRY_VERSION

WORKDIR /app

# Copy dependency files and shared package
COPY pyproject.toml poetry.lock* ./
COPY shared/ ./shared/

# Install base dependencies (sqlalchemy, psycopg2, alembic, pydantic-settings, shared)
RUN poetry install --no-interaction --no-ansi --only main --no-root

# ============================================================================
# Stage 2: API Service
# ============================================================================
FROM base AS api

# Install API dependencies (fastapi, uvicorn, jinja2, etc.)
RUN poetry install --no-interaction --no-ansi --only main --with api --no-root

# Copy API service code
COPY api-service/ ./api-service/
COPY scripts/ ./scripts/
COPY entrypoint.sh ./

# Create non-root user and set permissions
RUN addgroup --system appgroup && adduser --system --ingroup appgroup appuser && \
    chmod +x /app/entrypoint.sh && \
    chown -R appuser:appgroup /app

USER appuser

# Probes GET /health so Railway/Docker can detect a dead uvicorn process.
# Uses python's stdlib instead of curl/wget, neither of which ships with
# the slim base image.
HEALTHCHECK --interval=30s --timeout=5s --start-period=15s --retries=3 \
    CMD python -c "import os, urllib.request; urllib.request.urlopen('http://localhost:' + os.environ.get('PORT', '8000') + '/health', timeout=3)" || exit 1

CMD ["/app/entrypoint.sh"]

# ============================================================================
# Stage 3: Fetch Price Worker
# ============================================================================
FROM base AS fetch

# Install fetch dependencies (httpx, urllib3, yarl)
RUN poetry install --no-interaction --no-ansi --only main --with fetch --no-root

# Copy fetch_price worker code
COPY workers/fetch_price/ ./workers/fetch_price/

# Create non-root user and set permissions
RUN addgroup --system appgroup && adduser --system --ingroup appgroup appuser && \
    chown -R appuser:appgroup /app

USER appuser
CMD ["python", "-m", "fetch_price.main"]

# ============================================================================
# Stage 4: ML Workers (Daily & Weekly)
# ============================================================================
FROM base AS ml-worker

# Install ML dependencies (scikit-learn, numpy)
RUN poetry install --no-interaction --no-ansi --only main --with ml --no-root

# Copy daily worker code
COPY workers/daily/ ./workers/daily/

# Create non-root user and set permissions
RUN addgroup --system appgroup && adduser --system --ingroup appgroup appuser && \
    chown -R appuser:appgroup /app

USER appuser
# Default to daily worker (can be overridden in Railway)
CMD ["python", "-m", "workers.daily"]
