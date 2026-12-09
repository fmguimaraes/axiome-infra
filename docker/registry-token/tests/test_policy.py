from app.config import load_settings
from app.policy import decide_actions
from app.scope import RepositoryScope


def settings():
    return load_settings(
        {
            "TOKEN_SERVICE_ORG_CALLER_MAP": "org-a-caller:org-a,org-b-caller:org-b",
            "TOKEN_SERVICE_WORKER_CALLER": "worker-caller",
            "TOKEN_SERVICE_BASE_IMAGE_BUILDER_CALLER": "base-builder",
        }
    )


class TestOrgCallerGrant:
    def test_grants_push_and_pull_on_its_own_org_repository(self):
        # Arrange
        scope = RepositoryScope("repository", "client/org-a/foo", ("push", "pull"))
        # Act
        granted = decide_actions(settings(), "org-a-caller", scope)
        # Assert (FR44)
        assert granted == {"push", "pull"}

    def test_refuses_another_organisations_repository(self):
        # Arrange — org-a's caller asking for org-b's repository
        scope = RepositoryScope("repository", "client/org-b/foo", ("push", "pull"))
        # Act
        granted = decide_actions(settings(), "org-a-caller", scope)
        # Assert (EC47)
        assert granted == set()

    def test_grants_only_the_requested_actions(self):
        # Arrange — caller asked for pull only
        scope = RepositoryScope("repository", "client/org-a/foo", ("pull",))
        # Act
        granted = decide_actions(settings(), "org-a-caller", scope)
        # Assert
        assert granted == {"pull"}

    def test_unknown_caller_is_refused(self):
        # Arrange
        scope = RepositoryScope("repository", "client/org-a/foo", ("push", "pull"))
        # Act
        granted = decide_actions(settings(), "someone-else", scope)
        # Assert — deny by default
        assert granted == set()


class TestWorkerGrant:
    def test_worker_may_pull_a_client_repository(self):
        scope = RepositoryScope("repository", "client/org-a/foo", ("push", "pull"))
        granted = decide_actions(settings(), "worker-caller", scope)
        assert granted == {"pull"}

    def test_worker_may_pull_a_base_image_repository(self):
        scope = RepositoryScope("repository", "axiome/base-cpu", ("pull",))
        granted = decide_actions(settings(), "worker-caller", scope)
        assert granted == {"pull"}

    def test_worker_may_never_push(self):
        scope = RepositoryScope("repository", "client/org-a/foo", ("push",))
        granted = decide_actions(settings(), "worker-caller", scope)
        assert granted == set()


class TestBaseImageBuilderGrant:
    def test_builder_may_push_a_base_image_repository(self):
        scope = RepositoryScope("repository", "axiome/base-cpu", ("push", "pull"))
        granted = decide_actions(settings(), "base-builder", scope)
        assert granted == {"push", "pull"}

    def test_builder_may_not_push_a_client_repository(self):
        scope = RepositoryScope("repository", "client/org-a/foo", ("push",))
        granted = decide_actions(settings(), "base-builder", scope)
        assert granted == set()
