# The one local command for this repository: what CI's short gate (ci.yaml) runs, so the two
# cannot drift. CI calls `make verify`; the pre-push hook (.pre-commit-config.yaml) calls it too.
SHELLCHECK_FILES := release-lib.sh record-status/*.sh require-release-evidence/*.sh public-safety/*.sh check-shipped-urls/*.sh check-no-release-token.sh check-branch-pins.sh check-arm64-workflows.sh check-workflow-policy/check-workflow-policy.sh build-image/*.sh tests/*.sh check-workflow-policy/tests/*.sh .github/scripts/*.sh

.PHONY: verify
verify: ## Lint (shellcheck) and run every test script
	bash tests/test-check-no-release-token.sh
	bash check-no-release-token.sh
	bash check-workflow-policy/tests/test-check-workflow-policy.sh
	bash check-workflow-policy/check-workflow-policy.sh .
	bash .github/scripts/test-staging-verdict.sh
	shellcheck -x $(SHELLCHECK_FILES)
	bash tests/test-release-lib.sh
	bash tests/test-record-status.sh
	bash tests/test-require-release-evidence.sh
	bash tests/test-public-safety.sh
	bash tests/test-collect-urls.sh
	bash tests/test-all-checks-gate.sh
	bash tests/test-dependabot-auto-merge.sh
	bash tests/test-renovate-auto-merge.sh
	bash tests/test-dependency-rollup.sh
	bash tests/test-build-image-buildpacks.sh
	bash tests/test-build-image-buildah.sh
	bash tests/test-build-image-arm64.sh
	bash tests/test-push-arch-image.sh
	bash tests/test-install-pack.sh
	bash tests/test-install-crane.sh
	bash tests/test-check-branch-pins.sh
	CHECK_BRANCH_PINS=strict bash check-branch-pins.sh .github/workflows/*.y*ml */action.y*ml
	bash check-arm64-workflows.sh
	bash tests/test-check-arm64-workflows.sh
	bash tests/test-arm64-input-check.sh
