import base64

import jwt
import pytest
from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric import rsa
from fastapi.testclient import TestClient

from app.config import Settings, load_settings
from app.main import app, get_settings


@pytest.fixture
def keys(tmp_path):
    private_key = rsa.generate_private_key(public_exponent=65537, key_size=2048)
    key_path = tmp_path / "token-signing.key"
    key_path.write_bytes(
        private_key.private_bytes(
            encoding=serialization.Encoding.PEM,
            format=serialization.PrivateFormat.PKCS8,
            encryption_algorithm=serialization.NoEncryption(),
        )
    )
    public_pem = private_key.public_key().public_bytes(
        encoding=serialization.Encoding.PEM,
        format=serialization.PublicFormat.SubjectPublicKeyInfo,
    ).decode()
    return str(key_path), public_pem


@pytest.fixture
def client(keys):
    key_path, _ = keys
    settings: Settings = load_settings(
        {
            "TOKEN_SERVICE_ORG_CALLER_MAP": "org-a-caller:org-a",
            "TOKEN_SERVICE_CALLER_SECRETS": "org-a-caller:s3cret-a",
            "TOKEN_SERVICE_PRIVATE_KEY_PATH": key_path,
            "TOKEN_SERVICE_AUDIENCE": "axiome-registry",
        }
    )
    app.dependency_overrides[get_settings] = lambda: settings
    yield TestClient(app)
    app.dependency_overrides.clear()


def _basic_auth_header(username: str, password: str) -> dict:
    raw = f"{username}:{password}".encode()
    return {"Authorization": f"Basic {base64.b64encode(raw).decode()}"}


class TestHealthz:
    def test_reports_ok(self, client):
        assert client.get("/healthz").json() == {"status": "ok"}


class TestIssueToken:
    def test_unauthenticated_request_is_refused(self, client):
        response = client.get("/token", params={"scope": "repository:client/org-a/foo:pull"})
        assert response.status_code == 401

    def test_wrong_secret_is_refused(self, client):
        response = client.get(
            "/token",
            params={"scope": "repository:client/org-a/foo:pull"},
            headers=_basic_auth_header("org-a-caller", "wrong"),
        )
        assert response.status_code == 401

    def test_own_org_scope_grants_push_and_pull(self, client, keys):
        # Act
        response = client.get(
            "/token",
            params={"scope": "repository:client/org-a/foo:push,pull"},
            headers=_basic_auth_header("org-a-caller", "s3cret-a"),
        )
        # Assert
        assert response.status_code == 200
        _, public_pem = keys
        decoded = jwt.decode(response.json()["token"], public_pem, algorithms=["RS256"], audience="axiome-registry")
        assert decoded["access"] == [{"type": "repository", "name": "client/org-a/foo", "actions": ["push", "pull"]}]

    def test_another_organisations_repository_grants_no_access(self, client, keys):
        # Act (EC47)
        response = client.get(
            "/token",
            params={"scope": "repository:client/org-b/foo:push,pull"},
            headers=_basic_auth_header("org-a-caller", "s3cret-a"),
        )
        # Assert — authenticated, but the access array is empty: the registry refuses the op
        assert response.status_code == 200
        _, public_pem = keys
        decoded = jwt.decode(response.json()["token"], public_pem, algorithms=["RS256"], audience="axiome-registry")
        assert decoded["access"] == []
