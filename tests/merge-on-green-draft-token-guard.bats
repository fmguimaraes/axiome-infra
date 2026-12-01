#!/usr/bin/env bats
# tests/merge-on-green-draft-token-guard.bats — .github/workflows/ai-review-panel.yml
# + .github/workflows/terraform-ci.yml (AXI-2518, epic AXI-2280 CI Robustness, SI-041).
#
# Structural-only (python3 + yaml, like tests/dev-auto-promote-workflow.bats'
# UT-INFRA-306..309 and tests/ci-failure-alert-workflow.bats'
# UT-INFRA-900..902): parses the real YAML and asserts PER STEP, never a
# whole-file substring match, mirroring axiome-back's AXI-2281 precedent.
#
# What this guards (AXI-2511, bio-compute PRs #14/#15): merge-on-green used
# to (1) merge ANY PR, draft or not, the moment lenses+CI went green, and
# (2) merge with the bare `secrets.GITHUB_TOKEN`, whose commits never fire
# push-event workflows on `main`.
#
# UT-ID range: this story takes UT-INFRA-251801..251805 (the AXI-2518
# story-number-prefixed scheme used by AXI-1308's 130801.. block) — flagged
# in the story handback for collision-checking against any other in-flight
# story reserving the same band.

load 'helpers/setup'

PANEL_WORKFLOW="${BATS_TEST_DIRNAME}/../.github/workflows/ai-review-panel.yml"
TF_CI_WORKFLOW="${BATS_TEST_DIRNAME}/../.github/workflows/terraform-ci.yml"

setup() {
  stub_setup
}

py_panel() {
  python3 -c "$1" "$PANEL_WORKFLOW"
}

py_tfci() {
  python3 -c "$1" "$TF_CI_WORKFLOW"
}

@test "UT-INFRA-251801 a draft-check step reads .draft via the API and precedes Merge to main" {
  run py_panel '
import sys, yaml
d = yaml.safe_load(open(sys.argv[1]))
steps = d["jobs"]["merge-on-green"]["steps"]
draft_idx = next((i for i, s in enumerate(steps) if s.get("id") == "draft-check"), -1)
merge_idx = next((i for i, s in enumerate(steps) if s.get("name") == "Merge to main"), -1)
assert draft_idx >= 0, "no draft-check step"
assert merge_idx > draft_idx, (draft_idx, merge_idx)
draft_run = steps[draft_idx]["run"]
assert "gh api \"repos/$REPO/pulls/$PR\" --jq '"'"'.draft'"'"'" in draft_run, draft_run
assert "draft=true" in draft_run, draft_run
assert "GITHUB_OUTPUT" in draft_run, draft_run
'
  assert_success
}

@test "UT-INFRA-251802 Wait-for-CI and Merge-to-main both skip when draft-check reports a draft" {
  run py_panel "
import sys, yaml
d = yaml.safe_load(open(sys.argv[1]))
steps = d['jobs']['merge-on-green']['steps']
for name in ('Wait for CI (terraform-ci \"fmt + validate\" check) on head SHA', 'Merge to main'):
    matches = [s for s in steps if s.get('name') == name]
    assert len(matches) == 1, (name, len(matches))
    assert matches[0].get('if') == \"steps.draft-check.outputs.draft != 'true'\", matches[0]
"
  assert_success
}

@test "UT-INFRA-251803 the merge step prefers a user/App token, falling back to GITHUB_TOKEN only when unset" {
  run py_panel "
import sys, yaml
d = yaml.safe_load(open(sys.argv[1]))
steps = d['jobs']['merge-on-green']['steps']
merge = next(s for s in steps if s.get('name') == 'Merge to main')
assert merge['env']['GH_TOKEN'] == '\${{ secrets.MERGE_USER_TOKEN || secrets.GITHUB_TOKEN }}', merge['env']
assert merge['run'] == 'gh pr merge \"\$PR\" --repo \"\$REPO\" --squash --delete-branch', merge['run']
"
  assert_success
}

@test "UT-INFRA-251804 terraform-ci.yml declares workflow_dispatch as a manual-recovery escape hatch" {
  run py_tfci "
import sys, yaml
d = yaml.safe_load(open(sys.argv[1]))
triggers = d.get('on', d.get(True))
assert 'workflow_dispatch' in triggers, triggers
"
  assert_success
}

@test "UT-INFRA-251805 no automatic post-merge terraform-cd dispatch was added (apply has its own blast radius)" {
  run py_panel "
import sys, yaml
d = yaml.safe_load(open(sys.argv[1]))
steps = d['jobs']['merge-on-green']['steps']
joined = ' '.join((s.get('run') or '') for s in steps)
assert 'terraform-cd.yml' not in joined, joined
"
  assert_success
}
