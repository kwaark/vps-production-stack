"""Sample web service used to demonstrate the production stack.

It is deliberately small: the point of this repository is the infrastructure
around it. It exposes:

  GET /          a JSON greeting
  GET /health    liveness/readiness check used by Docker, NGINX and CI
  GET /metrics   Prometheus metrics (request count and latency per route)
"""

import logging
import os
import time

from fastapi import FastAPI, Request, Response
from prometheus_client import CONTENT_TYPE_LATEST, Counter, Histogram, generate_latest

APP_VERSION = os.getenv("APP_VERSION", "dev")

logging.basicConfig(
    level=os.getenv("LOG_LEVEL", "INFO"),
    format='{"time":"%(asctime)s","level":"%(levelname)s","msg":"%(message)s"}',
)
log = logging.getLogger("app")

REQUESTS = Counter(
    "http_requests_total",
    "HTTP requests handled by the app",
    ["method", "route", "status"],
)
LATENCY = Histogram(
    "http_request_duration_seconds",
    "HTTP request latency in seconds",
    ["method", "route"],
)

app = FastAPI(title="sample-app", version=APP_VERSION)


@app.middleware("http")
async def observe(request: Request, call_next):
    start = time.perf_counter()
    response = await call_next(request)
    # Use the route template (e.g. /items/{id}) so metric labels stay low-cardinality.
    route = request.scope.get("route")
    path = route.path if route is not None else "unmatched"
    if path != "/metrics":
        elapsed = time.perf_counter() - start
        REQUESTS.labels(request.method, path, str(response.status_code)).inc()
        LATENCY.labels(request.method, path).observe(elapsed)
        log.info("%s %s %s %.1fms", request.method, path, response.status_code, elapsed * 1000)
    return response


@app.get("/")
def index():
    return {"service": "sample-app", "version": APP_VERSION}


@app.get("/health")
def health():
    return {"status": "ok"}


@app.get("/metrics")
def metrics():
    return Response(generate_latest(), media_type=CONTENT_TYPE_LATEST)
