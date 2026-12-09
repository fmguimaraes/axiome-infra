from app.scope import RepositoryScope, parse_scopes


class TestParseScopes:
    def test_parses_a_single_repository_scope(self):
        assert parse_scopes("repository:client/org-a/foo:push,pull") == [
            RepositoryScope("repository", "client/org-a/foo", ("push", "pull"))
        ]

    def test_parses_multiple_space_separated_scopes(self):
        scopes = parse_scopes("repository:client/org-a/foo:pull repository:axiome/base-cpu:pull")
        assert [s.name for s in scopes] == ["client/org-a/foo", "axiome/base-cpu"]

    def test_empty_scope_yields_no_entries(self):
        assert parse_scopes("") == []

    def test_malformed_token_is_dropped(self):
        assert parse_scopes("not-a-scope") == []
