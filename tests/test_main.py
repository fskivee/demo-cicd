from fastapi.testclient import TestClient

from app.main import app

client = TestClient(app)


def test_health():
    response = client.get("/health")
    assert response.status_code == 200
    assert response.json() == {"status": "ok"}


def test_hello():
    response = client.get("/hello/World")
    assert response.status_code == 200
    assert response.json() == {"message": "Hello, World!"}


def test_hello_unicode():
    response = client.get("/hello/Zoë")
    assert response.status_code == 200
    assert response.json() == {"message": "Hello, Zoë!"}


def test_unknown_route():
    response = client.get("/nope")
    assert response.status_code == 404
