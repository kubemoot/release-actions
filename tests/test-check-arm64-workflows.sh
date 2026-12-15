#!/usr/bin/env bash
# Tests for check-arm64-workflows.sh: the real files are clean and each rule fails on a file that breaks it.
# Usage: bash tests/test-check-arm64-workflows.sh
# shellcheck disable=SC2016
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
script="${root}/check-arm64-workflows.sh"
work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
failures=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: want [$2] got [$3]"; failures=$((failures + 1)); fi; }
rc() { local r=0; (cd "$root" && bash "$script" "$@") >"${work}/out" 2>&1 || r=$?; echo "$r"; }
sha=0123456789abcdef0123456789abcdef01234567

check "the shared files are clean" 0 "$(rc)"

# mutate FILE SED_EXPR: a copy of a real file with one rule broken.
mutate() { sed -E "$2" "${root}/$1" > "${work}/$3"; }
workflow=.github/workflows/build-arm64-image.yaml

mutate "$workflow" 's|(run: sudo apt-get update.*)|\1 ${{ inputs.name }}|' expr.yaml
check "an expression in run: fails" 1 "$(rc "${work}/expr.yaml")"
check "...and says so" 1 "$(grep -c 'expression' "${work}/out")"
mutate arm64-tools/action.yaml 's|bash "\$\{build_image\}/install-pack.sh"|echo ${{ github.sha }}|' expr2.yaml
check "an expression in a composite run: fails" 1 "$(rc "${work}/expr2.yaml")"
mutate "$workflow" 's|(uses: actions/setup-go@)[0-9a-f]{40}|\1main #|' unpinned.yaml
check "an unpinned action fails" 1 "$(rc "${work}/unpinned.yaml")"
mutate "$workflow" 's|(uses: actions/setup-go)@[0-9a-f]{40}.*|\1@v7|' tagged.yaml
check "a tag pin fails" 1 "$(rc "${work}/tagged.yaml")"
mutate "$workflow" '/^    timeout-minutes:/d' notimeout.yaml
check "a hosted job without timeout-minutes fails" 1 "$(rc "${work}/notimeout.yaml")"
mutate "$workflow" 's|^      contents: read$|      contents: write|' perms.yaml
check "wider permissions fail" 1 "$(rc "${work}/perms.yaml")"
mutate "$workflow" "s|^    if: github.ref == 'refs/heads/main'|    if: true|" anyref.yaml
check "a hosted job not limited to main fails" 1 "$(rc "${work}/anyref.yaml")"
mutate "$workflow" 's|(SHA: \$\{\{ github.sha \}\})|\1\n          TOKEN: ${{ secrets.HARBOR_PASSWORD }}|' secret.yaml
check "a secret in the hosted job fails" 1 "$(rc "${work}/secret.yaml")"
mutate "$workflow" 's|(SHA: \$\{\{ github.sha \}\})|\1\n          R: ${{ vars.REGISTRY }}|' vars.yaml
check "a registry value in the hosted job fails" 1 "$(rc "${work}/vars.yaml")"
mutate .github/workflows/index-arm64-image.yaml '/^    timeout-minutes:/d' noidxtimeout.yaml
check "an in-cluster job without timeout-minutes fails" 1 "$(rc "${work}/noidxtimeout.yaml")"
mutate .github/workflows/index-arm64-image.yaml "s|^    if: github.ref == 'refs/heads/main'|    if: true|" idxany.yaml
check "an in-cluster job not limited to main fails" 1 "$(rc "${work}/idxany.yaml")"
check "a missing file is a tool error" 64 "$(rc "${work}/none.yaml")"
printf 'runs:\n  using: composite\n  steps:\n    - uses: a/b@%s\n' "$sha" > "${work}/ok.yaml"
check "a pinned composite is clean" 0 "$(rc "${work}/ok.yaml")"

[ "$failures" -eq 0 ] || exit 1
echo "all check-arm64-workflows tests passed"
