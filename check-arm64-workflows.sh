#!/usr/bin/env bash
# Check the rules the shared arm64 workflows and actions must keep (the reviewer's checklist as a check):
#   - no `run:` block holds a ${{ }} expression: values reach a script through env;
#   - every `uses:` of another repository is pinned by a full commit sha;
#   - a hosted arm64 job (runs-on ubuntu-24.04-arm) has exactly `permissions: contents: read`, a
#     timeout-minutes, builds on main only, and holds no secret, vars, registry value, login or
#     homelab runner: Harbor is pushed to from the in-cluster runner alone;
#   - a job on homelab-runners builds on main only and has a timeout-minutes.
#
# Usage: check-arm64-workflows.sh [FILE ...]   (default: the arm64 actions and workflows of this repository)
# Exit: 0 clean, 1 findings, 64 a tool or file error. Needs yq (v4) and jq. Tested by tests/test-check-arm64-workflows.sh.
set -euo pipefail

for tool in yq jq; do command -v "$tool" >/dev/null || { echo "$tool is required" >&2; exit 64; }; done
findings=0
finding() { echo "$1: $2"; findings=1; }

# runs FILE: every run: block of the file, NUL separated.
runs() { yq -o=json '[.. | select(type == "!!map" and has("run")) | .run] | .[]' "$1" | jq -r '.'; }

# uses FILE: every uses: value of the file, one per line.
uses() { yq -o=json '[.. | select(type == "!!map" and has("uses")) | .uses] | .[]' "$1" | jq -r '.'; }

check_file() {
  local file="$1" job name text bad
  # shellcheck disable=SC2016
  if grep -qF '${{' <<<"$(runs "$file")"; then finding "$file" "a run: block holds a \${{ }} expression; pass it through env"; fi
  bad="$(uses "$file" | grep -vE '^\./' | grep -vE '^[^@]+@[0-9a-f]{40}$' || true)"
  [ -z "$bad" ] || finding "$file" "uses not pinned by a full commit sha: ${bad}"
  # Jobs exist in workflows only.
  [ "$(yq '.jobs // "" | tag' "$file")" = "!!map" ] || return 0
  for name in $(yq -r '.jobs | keys | .[]' "$file"); do
    job="$(yq -o=json ".jobs.\"${name}\"" "$file")"
    case "$(jq -r '.["runs-on"] // ""' <<<"$job")" in
      ubuntu-24.04-arm)
        [ "$(jq -c '.permissions' <<<"$job")" = '{"contents":"read"}' ] || finding "$file" "${name}: a hosted arm64 job must have exactly permissions: contents: read"
        jq -e '.["timeout-minutes"] != null' <<<"$job" >/dev/null || finding "$file" "${name}: a hosted arm64 job needs timeout-minutes"
        jq -e '.if // "" | contains("refs/heads/main")' <<<"$job" >/dev/null || finding "$file" "${name}: a hosted arm64 job must build on main only"
        text="$(jq -r '.' <<<"$job")"
        if grep -qiE 'secrets\.|vars\.|HARBOR|crane auth|docker login|homelab-runners' <<<"$text"; then
          finding "$file" "${name}: a hosted arm64 job must hold no secret, vars, Harbor or registry value, login or homelab runner"
        fi ;;
      homelab-runners)
        jq -e '.["timeout-minutes"] != null' <<<"$job" >/dev/null || finding "$file" "${name}: an in-cluster job needs timeout-minutes"
        jq -e '.if // "" | contains("refs/heads/main")' <<<"$job" >/dev/null || finding "$file" "${name}: an in-cluster arm64 job must run on main only" ;;
    esac
  done
}

main() {
  local files=("$@") f
  if [ "${#files[@]}" -eq 0 ]; then
    files=(arm64-tools/action.yaml arm64-handoff/action.yaml push-arm64-image/action.yaml
      .github/workflows/build-arm64-image.yaml .github/workflows/index-arm64-image.yaml)
  fi
  for f in "${files[@]}"; do
    [ -f "$f" ] || { echo "no such file: ${f}" >&2; exit 64; }
    check_file "$f"
  done
  [ "$findings" -eq 0 ] && echo "arm64 workflows: ${#files[@]} files checked, clean"
  return "$findings"
}

main "$@"
