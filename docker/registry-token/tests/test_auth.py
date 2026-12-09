from app.auth import authenticate
from app.config import load_settings


def settings():
    return load_settings({"TOKEN_SERVICE_CALLER_SECRETS": "org-a-caller:s3cret-a"})


class TestAuthenticate:
    def test_correct_secret_resolves_the_caller_id(self):
        assert authenticate(settings(), "org-a-caller", "s3cret-a") == "org-a-caller"

    def test_wrong_secret_is_refused(self):
        assert authenticate(settings(), "org-a-caller", "wrong") is None

    def test_unknown_caller_is_refused(self):
        assert authenticate(settings(), "nobody", "s3cret-a") is None

    def test_missing_credentials_are_refused(self):
        assert authenticate(settings(), None, None) is None
