import jwt
import pytest
from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric import rsa

from app.config import load_settings
from app.scope import RepositoryScope
from app.tokens import access_claim, build_claims, sign_token


@pytest.fixture(scope="module")
def keypair():
    private_key = rsa.generate_private_key(public_exponent=65537, key_size=2048)
    private_pem = private_key.private_bytes(
        encoding=serialization.Encoding.PEM,
        format=serialization.PrivateFormat.PKCS8,
        encryption_algorithm=serialization.NoEncryption(),
    ).decode()
    public_pem = private_key.public_key().public_bytes(
        encoding=serialization.Encoding.PEM,
        format=serialization.PublicFormat.SubjectPublicKeyInfo,
    ).decode()
    return private_pem, public_pem


class TestAccessClaim:
    def test_empty_grant_yields_no_access_entry(self):
        scope = RepositoryScope("repository", "client/org-a/foo", ("push", "pull"))
        assert access_claim(scope, set()) == []

    def test_grant_preserves_requested_action_order(self):
        scope = RepositoryScope("repository", "client/org-a/foo", ("push", "pull"))
        claim = access_claim(scope, {"pull"})
        assert claim == [{"type": "repository", "name": "client/org-a/foo", "actions": ["pull"]}]


class TestBuildClaims:
    def test_sets_expiry_from_ttl(self):
        settings = load_settings({"TOKEN_SERVICE_TTL_SECONDS": "300"})
        claims = build_claims(settings, subject="org-a-caller", access=[], now=1000.0)
        assert claims["iat"] == 1000
        assert claims["exp"] == 1300


class TestSignToken:
    def test_token_verifies_against_the_matching_public_key(self, keypair):
        # Arrange
        private_pem, public_pem = keypair
        settings = load_settings({"TOKEN_SERVICE_ISSUER": "iss", "TOKEN_SERVICE_AUDIENCE": "aud"})
        claims = build_claims(settings, subject="org-a-caller", access=[])
        # Act
        token = sign_token(claims, private_pem)
        decoded = jwt.decode(token, public_pem, algorithms=["RS256"], audience="aud")
        # Assert
        assert decoded["sub"] == "org-a-caller"

    def test_token_is_refused_by_a_different_key(self, keypair):
        # Arrange
        private_pem, _ = keypair
        other_key = rsa.generate_private_key(public_exponent=65537, key_size=2048)
        other_public_pem = other_key.public_key().public_bytes(
            encoding=serialization.Encoding.PEM,
            format=serialization.PublicFormat.SubjectPublicKeyInfo,
        ).decode()
        settings = load_settings({})
        claims = build_claims(settings, subject="org-a-caller", access=[])
        token = sign_token(claims, private_pem)
        # Act / Assert
        with pytest.raises(jwt.InvalidSignatureError):
            jwt.decode(token, other_public_pem, algorithms=["RS256"], audience=settings.audience)
