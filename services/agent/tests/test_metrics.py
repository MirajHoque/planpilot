"""Tests for GET /metrics: same metric names as the Go services."""

from fastapi.testclient import TestClient

from agent.main import app

client = TestClient(app)


def test_metrics_count_requests_by_route():
    client.get("/health")
    res = client.get("/metrics")
    assert res.status_code == 200
    assert 'http_requests_total{method="GET",route="/health",status="200"}' in res.text


def test_unknown_paths_share_one_label():
    client.get("/no-such-path-123")
    body = client.get("/metrics").text
    assert 'route="unmatched"' in body
    assert "no-such-path-123" not in body


def test_metrics_scrapes_are_not_counted():
    client.get("/metrics")
    assert 'route="/metrics"' not in client.get("/metrics").text
