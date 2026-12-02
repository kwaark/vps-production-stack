from fastapi.testclient import TestClient

from main import app

client = TestClient(app)


def test_health():
    r = client.get("/health")
    assert r.status_code == 200
    assert r.json() == {"status": "ok"}


def test_index_reports_version():
    r = client.get("/")
    assert r.status_code == 200
    assert r.json()["service"] == "sample-app"


def test_metrics_count_requests_by_route_template():
    client.get("/health")
    body = client.get("/metrics").text
    assert 'http_requests_total{method="GET",route="/health",status="200"}' in body
    assert "http_request_duration_seconds_bucket" in body
    # /metrics itself is not counted, to keep scrapes out of the numbers.
    assert 'route="/metrics"' not in body


def test_unknown_route_is_grouped():
    client.get("/does-not-exist")
    body = client.get("/metrics").text
    assert 'route="unmatched",status="404"' in body
