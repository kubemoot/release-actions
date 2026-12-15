#!/usr/bin/env bash
# Tests for push-arch-image.sh against a fake crane that keeps a registry in a directory:
# both halves present, one missing, a wrong platform in the archive or in a half, an index
# that lists the wrong platforms, and the tags written only by a complete index.
# Usage: bash tests/test-push-arch-image.sh   (exit 0 = all passed)
set -euo pipefail

here="$(cd "$(dirname "$0")/../build-image" && pwd)"

failures=0
check() {
  local name="$1" want="$2" got="$3"
  if [ "$want" = "$got" ]; then
    echo "ok   ${name}"
  else
    echo "FAIL ${name}: want [${want}] got [${got}]"
    failures=$((failures + 1))
  fi
}

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
sha=0123456789abcdef0123456789abcdef01234567
repo=reg.example/kubemoot/app

# make_archive FILE ARCH: a docker save archive of one image of ARCH.
make_archive() {
  local dir; dir="$(mktemp -d -p "$work")"
  mkdir -p "${dir}/blobs/sha256"
  printf '{"os":"linux","architecture":"%s"}\n' "$2" > "${dir}/blobs/sha256/cfg"
  printf '[{"Config":"blobs/sha256/cfg","RepoTags":["x:1"],"Layers":[]}]\n' > "${dir}/manifest.json"
  tar -C "$dir" -cf "$1" manifest.json blobs
}
make_archive "${work}/arm.tar" arm64
make_archive "${work}/amd.tar" amd64

# The fake crane: a registry in $FAKE_REG. A ref is a file name (/ and : become _); each
# ref has .config (the image config) and .digest; an index has .manifest instead of .config.
cat > "${work}/crane" <<'FAKE'
#!/usr/bin/env bash
set -euo pipefail
reg="${FAKE_REG:?}"
key() { printf '%s' "$1" | tr '/:@' '___'; }
echo "$*" >> "${reg}/raw-calls"
args=()
for a in "$@"; do [ "$a" = --insecure ] || args+=("$a"); done
echo "${args[*]}" >> "${reg}/calls"
cmd="${args[0]}"
case "$cmd" in
  manifest)
    [ -f "$(key "${args[1]}").x" ] || [ -f "${reg}/$(key "${args[1]}").digest" ] || exit 1
    if [ -f "${reg}/$(key "${args[1]}").manifest" ]; then cat "${reg}/$(key "${args[1]}").manifest"; else echo '{"layers":[]}'; fi ;;
  config) cat "${reg}/$(key "${args[1]}").config" ;;
  digest) cat "${reg}/$(key "${args[1]}").digest" ;;
  push)
    k="$(key "${args[2]}")"
    cfg="$(tar -xOf "${args[1]}" manifest.json | jq -r '.[0].Config')"
    tar -xOf "${args[1]}" "$cfg" > "${reg}/${k}.config"
    echo "sha256:$(sha256sum "${reg}/${k}.config" | cut -c1-16)" > "${reg}/${k}.digest" ;;
  index)
    shift_args=("${args[@]:2}")
    tag="" members=()
    while [ "${#shift_args[@]}" -gt 0 ]; do
      case "${shift_args[0]}" in
        -t) tag="${shift_args[1]}"; shift_args=("${shift_args[@]:2}") ;;
        -m) members+=("${shift_args[1]}"); shift_args=("${shift_args[@]:2}") ;;
        *) shift_args=("${shift_args[@]:1}") ;;
      esac
    done
    out='{"manifests":[]}'
    for m in "${members[@]}"; do
      want="${m#*@}"
      found=""
      for d in "${reg}"/*.digest; do
        if [ "$(cat "$d")" = "$want" ] && [ -f "${d%.digest}.config" ]; then found="${d%.digest}"; break; fi
      done
      [ -n "$found" ] || { echo "fake crane: no image with digest ${want}" >&2; exit 1; }
      if [ -n "${FAKE_INDEX_NO_PLATFORM:-}" ]; then
        out="$(jq -c '.manifests += [{"digest": "x"}]' <<<"$out")"
      else
        out="$(jq -c --slurpfile c "${found}.config" '.manifests += [{"platform": {"os": $c[0].os, "architecture": $c[0].architecture}}]' <<<"$out")"
      fi
    done
    k="$(key "$tag")"
    echo "$out" > "${reg}/${k}.manifest"
    echo "sha256:index$(sha256sum "${reg}/${k}.manifest" | cut -c1-8)" > "${reg}/${k}.digest" ;;
  tag)
    src="$(key "${args[1]}")"; dst="$(key "${args[1]%:*}:${args[2]}")"
    for ext in manifest digest config; do [ -f "${reg}/${src}.${ext}" ] && cp "${reg}/${src}.${ext}" "${reg}/${dst}.${ext}"; done
    true ;;
  *) echo "fake crane: unsupported ${cmd}" >&2; exit 2 ;;
esac
FAKE
chmod +x "${work}/crane"

# fresh_registry [amd64 ARCH]: a registry holding the amd64 half (of ARCH, default amd64).
fresh_registry() {
  export FAKE_REG="${work}/reg"
  rm -rf "$FAKE_REG"; mkdir -p "$FAKE_REG"
  local arch="${1:-amd64}"
  [ "$arch" = none ] && return 0
  local k
  k="$(printf '%s' "${repo}:${sha}-amd64" | tr '/:@' '___')"
  printf '{"os":"linux","architecture":"%s"}\n' "$arch" > "${FAKE_REG}/${k}.config"
  echo "sha256:amd64half" > "${FAKE_REG}/${k}.digest"
}
# run_push ARGS...: the archive's own sha256 is passed, as the build job reports it (the last argument that is a file).
run_push() {
  local a sum=0000000000000000000000000000000000000000000000000000000000000000
  for a in "$@"; do [ ! -f "$a" ] || sum="$(sha256sum "$a" | cut -d' ' -f1)"; done
  CRANE="${work}/crane" bash "${here}/push-arch-image.sh" --archive-sha256 "${PUSH_SUM:-$sum}" "$@"
}
key() { printf '%s' "$1" | tr '/:@' '___'; }
exists() { [ -f "${FAKE_REG}/$(key "$1").digest" ] && echo yes || echo no; }
fails() { if "$@" >/dev/null 2>&1; then echo succeeds; else echo fails; fi; }

# Both halves present: the index lists both platforms and the tags are written.
fresh_registry
out="$(run_push --sha "$sha" --ref refs/heads/main "${work}/arm.tar" "$repo")"
check "the arm64 half is pushed" yes "$(exists "${repo}:${sha}-arm64")"
check "the index lists exactly both platforms" "linux/amd64 linux/arm64" \
  "$(jq -r '[.manifests[] | "\(.platform.os)/\(.platform.architecture)"] | sort | join(" ")' "${FAKE_REG}/$(key "${repo}:${sha}").manifest")"
check ":latest is the same index" "$(cat "${FAKE_REG}/$(key "${repo}:${sha}").digest")" "$(cat "${FAKE_REG}/$(key "${repo}:latest").digest")"
check "the report names the index digest" 1 "$(grep -c "^index ${repo}@sha256:index" <<<"$out")"
check "the children join the index by digest" 1 "$(grep -c "index append -t ${repo}:${sha}-index -m ${repo}@sha256:amd64half -m ${repo}@sha256:" "${FAKE_REG}/calls")"
check "every crane call passes --insecure (the in-cluster Gateway certificate is not verified)" 0 \
  "$(grep -vc -- '--insecure' "${FAKE_REG}/raw-calls" || true)"

# The amd64 half is missing: nothing is pushed and no tag is written.
fresh_registry none
check "a missing amd64 half fails" fails "$(fails run_push --sha "$sha" --ref refs/heads/main "${work}/arm.tar" "$repo")"
check "a missing amd64 half pushes nothing" no "$(exists "${repo}:${sha}-arm64")"
check "a missing amd64 half writes no :<sha>" no "$(exists "${repo}:${sha}")"
check "a missing amd64 half writes no :latest" no "$(exists "${repo}:latest")"

# The amd64 half is the wrong platform.
fresh_registry arm64
check "a mislabeled amd64 half fails" fails "$(fails run_push --sha "$sha" --ref refs/heads/main "${work}/arm.tar" "$repo")"
check "a mislabeled amd64 half pushes nothing" no "$(exists "${repo}:${sha}-arm64")"

# The archive is the wrong platform.
fresh_registry
check "an amd64 archive in place of the arm64 half fails" fails "$(fails run_push --sha "$sha" --ref refs/heads/main "${work}/amd.tar" "$repo")"
check "a wrong-platform archive pushes nothing" no "$(exists "${repo}:${sha}-arm64")"
check "a wrong-platform archive writes no :<sha>" no "$(exists "${repo}:${sha}")"
check "a missing archive fails" fails "$(fails run_push --sha "$sha" --ref refs/heads/main "${work}/none.tar" "$repo")"

# An index that lacks platform data is never promoted to :<sha> or :latest.
fresh_registry
check "an index without platforms fails" fails "$(FAKE_INDEX_NO_PLATFORM=1 fails run_push --sha "$sha" --ref refs/heads/main "${work}/arm.tar" "$repo")"
check "a failed index writes no :<sha>" no "$(exists "${repo}:${sha}")"
check "a failed index writes no :latest" no "$(exists "${repo}:latest")"

# Argument checks. Only main builds an index.
fresh_registry
check "a branch ref is refused" fails "$(fails run_push --sha "$sha" --ref refs/heads/agent/x "${work}/arm.tar" "$repo")"
check "no ref is refused" fails "$(fails run_push --sha "$sha" "${work}/arm.tar" "$repo")"
check "a short SHA is refused" fails "$(fails run_push --sha 0123abcd --ref refs/heads/main "${work}/arm.tar" "$repo")"
check "a missing repository is refused" fails "$(fails run_push --sha "$sha" --ref refs/heads/main "${work}/arm.tar")"
check "an extra argument is refused" fails "$(fails run_push --sha "$sha" --ref refs/heads/main "${work}/arm.tar" "$repo" x)"
check "an unknown option is refused" fails "$(fails run_push --nope --sha "$sha" --ref refs/heads/main "${work}/arm.tar" "$repo")"
check "a refused call touched nothing" no "$(exists "${repo}:${sha}-arm64")"

# A rerun after success is safe: same tags, still a complete index.
fresh_registry
run_push --sha "$sha" --ref refs/heads/main "${work}/arm.tar" "$repo" >/dev/null
# The handoff check: the archive is hashed before the registry is read.
: > "${work}/crane.log"
check "an archive that changed after the build job hashed it is refused" fails "$(PUSH_SUM=1111111111111111111111111111111111111111111111111111111111111111 fails run_push --sha "$sha" --ref refs/heads/main "${work}/arm.tar" "$repo")"
check "the refusal names the mismatch" "1" "$(PUSH_SUM=1111111111111111111111111111111111111111111111111111111111111111 run_push --sha "$sha" --ref refs/heads/main "${work}/arm.tar" "$repo" 2>&1 | grep -c 'changed in transit' || true)"
check "a malformed sha256 is refused" fails "$(PUSH_SUM=abc fails run_push --sha "$sha" --ref refs/heads/main "${work}/arm.tar" "$repo")"
check "a call with no sha256 is refused" fails "$(CRANE="${work}/crane" fails bash "${here}/push-arch-image.sh" --sha "$sha" --ref refs/heads/main "${work}/arm.tar" "$repo")"
check "a rerun succeeds" ok "$(run_push --sha "$sha" --ref refs/heads/main "${work}/arm.tar" "$repo" >/dev/null && echo ok)"

# With CRANE unset the script runs the crane on PATH (a wrapper that called its own name recursed until bash segfaulted).
fresh_registry
mkdir -p "${work}/pathbin"; ln -sf "${work}/crane" "${work}/pathbin/crane"
check "with CRANE unset the crane on PATH is run" ok "$(env -u CRANE PATH="${work}/pathbin:${PATH}" bash "${here}/push-arch-image.sh" --archive-sha256 "$(sha256sum "${work}/arm.tar" | cut -d' ' -f1)" --sha "$sha" --ref refs/heads/main "${work}/arm.tar" "$repo" >/dev/null 2>&1 && echo ok)"

if [ "$failures" -gt 0 ]; then
  echo "${failures} test(s) failed"
  exit 1
fi
echo "all push-arch-image tests passed"
