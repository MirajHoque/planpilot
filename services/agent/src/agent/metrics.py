"""metrics.py — Prometheus metrics, the same names and labels as libs/go/metrics."""

from fastapi import Request
from prometheus_client import CONTENT_TYPE_LATEST, Counter, Histogram, generate_latest
from starlette.responses import Response

REQUESTS = Counter(
    "http_requests_total",
    "HTTP requests handled, by method, route and status.",
    ["method", "route", "status"],
)
DURATION = Histogram(
    "http_request_duration_seconds",
    "HTTP request duration in seconds, by method and route.",
    ["method", "route"],
)


def route_of(request: Request) -> str:
    """The route template (/api/v1/agent/actions/{action_id}), not the raw path."""
    route = request.scope.get("route")
    return getattr(route, "path", "unmatched")


def observe(request: Request, status: int, seconds: float) -> None:
    route = route_of(request)
    REQUESTS.labels(request.method, route, str(status)).inc()
    DURATION.labels(request.method, route).observe(seconds)


def metrics_response() -> Response:
    return Response(generate_latest(), media_type=CONTENT_TYPE_LATEST)
