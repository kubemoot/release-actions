# The one local command for this repository: what CI's short gate (ci.yaml) runs, so the two
# cannot drift. CI calls `make verify`; the pre-push hook (.pre-commit-config.yaml) calls it too.
SHELLCHECK_FILES := release-lib.sh record-status/*.sh require-release-evidence/*.sh public-safety/*.sh no-silent-removal/*.sh check-shipped-urls/*.sh check-no-release-token.sh check-branch-pins.sh check-arm64-workflows.sh check-workflow-policy/check-workflow-policy.sh build-image/*.sh tests/*.sh check-workflow-policy/tests/*.sh .github/scripts/*.sh

.PHONY: verify
verify: ## Lint (shellcheck) and run every test script
	@# every test script, found by glob: a hand-kept list once let tests never run
	@for t in tests/test-*.sh check-workflow-policy/tests/test-*.sh .github/scripts/test-*.sh; do \
	  echo "bash $$t"; bash "$$t" || exit 1; \
	done
	bash check-no-release-token.sh
	bash check-workflow-policy/check-workflow-policy.sh .
	shellcheck -x $(SHELLCHECK_FILES)
	CHECK_BRANCH_PINS=strict bash check-branch-pins.sh .github/workflows/*.y*ml */action.y*ml
	bash check-arm64-workflows.sh
