#!/usr/bin/env bash
# Tests for build-image-arm64.sh: the native-arm64 guard, the pack and docker arguments, the
# platform check of the saved archive, and a whole run against fake pack and docker.
# Usage: bash tests/test-build-image-arm64.sh   (exit 0 = all passed)
set -euo pipefail

here="$(cd "$(dirname "$0")/../build-image" && pwd)"
# shellcheck source-path=SCRIPTDIR source=../build-image/build-image-arm64.sh
source "${here}/build-image-arm64.sh"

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
check_fails() {
  local name="$1"; shift
  if ( "$@" ) >/dev/null 2>&1; then check "$name" "fails" "succeeds"; else check "$name" "fails" "fails"; fi
}

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
sha=0123456789abcdef0123456789abcdef01234567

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
check "archive_platform reads an arm64 archive" linux/arm64 "$(archive_platform "${work}/arm.tar")"
check "archive_platform reads an amd64 archive" linux/amd64 "$(archive_platform "${work}/amd.tar")"
check_fails "archive_platform refuses a missing file" archive_platform "${work}/none.tar"
echo junk > "${work}/junk.tar"
check_fails "archive_platform refuses a file that is not an archive" archive_platform "${work}/junk.tar"
dir="$(mktemp -d -p "$work")"
printf '[{"Config":"a","Layers":[]},{"Config":"b","Layers":[]}]' > "${dir}/manifest.json"
tar -C "$dir" -cf "${work}/two.tar" manifest.json
check_fails "archive_platform refuses an archive of two images" archive_platform "${work}/two.tar"

check "an aarch64 host is accepted" ok "$(HOST_ARCH=aarch64 require_arm64_host && echo ok)"
check "an arm64 host is accepted" ok "$(HOST_ARCH=arm64 require_arm64_host && echo ok)"
check_fails "an x86_64 host is refused" env HOST_ARCH=x86_64 bash -c "source '${here}/build-image-arm64.sh'; require_arm64_host"

pargs="$(pack_args img:1 /ctx builder@sha256:b run@sha256:r $'BP_JVM_VERSION=25\nBP_X=a=b\n' $'a/one\nb/two\n')"
check "pack builds natively for linux/arm64" "--platform linux/arm64" "$(jq -r '. as $a | [range(0; length - 1) | select($a[.] == "--platform") | "\($a[.]) \($a[. + 1])"] | .[0]' <<<"$pargs")"
check "pack gets the pinned builder and run image" "builder@sha256:b run@sha256:r" \
  "$(jq -r '. as $a | "\($a[index("--builder") + 1]) \($a[index("--run-image") + 1])"' <<<"$pargs")"
check "each env is a separate --env" '["BP_JVM_VERSION=25","BP_X=a=b"]' \
  "$(jq -c '. as $a | [range(0; length - 1) | select($a[.] == "--env") | $a[. + 1]]' <<<"$pargs")"
check "the buildpacks keep their order" '["a/one","b/two"]' \
  "$(jq -c '. as $a | [range(0; length - 1) | select($a[.] == "--buildpack") | $a[. + 1]]' <<<"$pargs")"
pargs="$(pack_args img:1 /ctx b r "" "")"
check "no --env or --buildpack when none are given" 0 "$(jq '[.[] | select(. == "--env" or . == "--buildpack")] | length' <<<"$pargs")"

dargs="$(docker_args img:1 /ctx sub/Dockerfile $'a=b\n')"
check "docker builds natively for linux/arm64" "build --platform linux/arm64" "$(jq -r '.[0:3] | join(" ")' <<<"$dargs")"
check "docker gets the Dockerfile, the tag, the label and the context last" \
  '["--file","/ctx/sub/Dockerfile","--tag","img:1","--label","a=b","/ctx"]' "$(jq -c '.[3:]' <<<"$dargs")"

# A whole run against a fake pack and docker. The fake pack records its arguments; the fake
# docker records its arguments and writes ARCHIVE_ARCH's archive on `save`.
mkdir -p "${work}/ctx"
echo hello > "${work}/ctx/app.txt"
echo 'FROM scratch' > "${work}/ctx/Dockerfile"
cat > "${work}/pack" <<FAKE
#!/usr/bin/env bash
if [ "\$1 \$2" = "builder inspect" ]; then
  printf '%s\n' "\$@" > "${work}/pack.inspect.args"
  cat "${work}/inspect.json"
  exit 0
fi
printf '%s\n' "\$@" > "${work}/pack.args"
FAKE
# The builder holds two versions of nodejs and one of procfile, as Paketo builders do.
cat > "${work}/inspect.json" <<'JSON'
{"remote_info":{"buildpacks":[{"id":"paketo-buildpacks/nodejs","version":"9.2.0"},{"id":"paketo-buildpacks/nodejs","version":"10.1.0"},{"id":"paketo-buildpacks/procfile","version":"5.11.0"}]},"local_info":null}
JSON
cat > "${work}/docker" <<FAKE
#!/usr/bin/env bash
printf '%s\n' "\$@" > "${work}/docker.\$1.args"
if [ "\$1" = save ]; then cp "${work}/\${ARCHIVE_ARCH:-arm}.tar" "\$3"; fi
FAKE
chmod +x "${work}/pack" "${work}/docker"
run_main() { HOST_ARCH=aarch64 PACK="${work}/pack" DOCKER="${work}/docker" main "$@"; }

run_main --sha "$sha" --builder builder --run-image run-base --buildpack paketo-buildpacks/nodejs \
  --env BP_NODE_RUN_SCRIPTS=build "${work}/ctx" "${work}/out" >/dev/null
check "pack is called with build" build "$(sed -n 1p "${work}/pack.args")"
check "the local image is named for the commit" "arm64-build/image:${sha}" "$(sed -n 2p "${work}/pack.args")"
check "the pinned builder is used" 1 "$(grep -c '^docker.io/paketobuildpacks/ubuntu-noble-builder:.*@sha256:' "${work}/pack.args")"
check "the pinned run image is used" 1 "$(grep -c '^docker.io/paketobuildpacks/ubuntu-noble-run:.*@sha256:' "${work}/pack.args")"
check "the image is saved" "save --output ${work}/out/image.tar arm64-build/image:${sha}" "$(paste -sd' ' "${work}/docker.save.args")"
check "image.tar is written" yes "$([ -s "${work}/out/image.tar" ] && echo yes || echo no)"
check "a bare buildpack id runs as the newest version the builder holds" 1 "$(grep -cx 'paketo-buildpacks/nodejs@10.1.0' "${work}/pack.args")"
check "the builder that is inspected is the pinned builder" 1 "$(grep -c '^docker.io/paketobuildpacks/ubuntu-noble-builder:.*@sha256:' "${work}/pack.inspect.args")"
check_fails "a buildpack the builder does not hold is refused" env HOST_ARCH=aarch64 PACK="${work}/pack" DOCKER="${work}/docker" \
  bash "${here}/build-image-arm64.sh" --sha "$sha" --builder builder --run-image run-base --buildpack paketo-buildpacks/none "${work}/ctx" "${work}/out3"
check "no docker build in buildpacks mode" no "$([ -e "${work}/docker.build.args" ] && echo yes || echo no)"

run_main --sha "$sha" --dockerfile Dockerfile --label org.opencontainers.image.revision="$sha" \
  "${work}/ctx" "${work}/out2" >/dev/null
check "Dockerfile mode runs docker build" build "$(sed -n 1p "${work}/docker.build.args")"
check "Dockerfile mode builds for linux/arm64" "--platform linux/arm64" "$(sed -n 2,3p "${work}/docker.build.args" | paste -sd' ')"
check "Dockerfile mode writes image.tar" yes "$([ -s "${work}/out2/image.tar" ] && echo yes || echo no)"

check_fails "an archive of another platform is refused" env ARCHIVE_ARCH=amd HOST_ARCH=aarch64 PACK="${work}/pack" DOCKER="${work}/docker" \
  bash "${here}/build-image-arm64.sh" --sha "$sha" "${work}/ctx" "${work}/out3"
check "a refused archive is removed" no "$([ -e "${work}/out3/image.tar" ] && echo yes || echo no)"
check_fails "a non-arm64 host builds nothing" env HOST_ARCH=x86_64 PACK="${work}/pack" DOCKER="${work}/docker" \
  bash "${here}/build-image-arm64.sh" --sha "$sha" "${work}/ctx" "${work}/out4"
check "a refused host leaves no output" no "$([ -e "${work}/out4" ] && echo yes || echo no)"
check_fails "a short SHA" run_main --sha 0123abcd "${work}/ctx" "${work}/o"
check_fails "no SHA" run_main "${work}/ctx" "${work}/o"
check_fails "a missing context" run_main --sha "$sha" "${work}/nowhere" "${work}/o"
check_fails "a missing output argument" run_main --sha "$sha" "${work}/ctx"
check_fails "an unknown builder" run_main --sha "$sha" --builder nothing "${work}/ctx" "${work}/o"
check_fails "a bad --env" run_main --sha "$sha" --env bad "${work}/ctx" "${work}/o"
check_fails "a bad --buildpack" run_main --sha "$sha" --buildpack 'a"b' "${work}/ctx" "${work}/o"
check_fails "a missing Dockerfile" run_main --sha "$sha" --dockerfile Nope "${work}/ctx" "${work}/o"
check_fails "--env with --dockerfile" run_main --sha "$sha" --dockerfile Dockerfile --env A=1 "${work}/ctx" "${work}/o"
check_fails "--label without --dockerfile" run_main --sha "$sha" --label a=b "${work}/ctx" "${work}/o"
check_fails "an unknown option" run_main --sha "$sha" --nope "${work}/ctx" "${work}/o"
check "the script holds no registry credential" 0 "$(grep -v '^[[:space:]]*#' "${here}/build-image-arm64.sh" | grep -ciE 'docker login|crane|HARBOR|PUSH_SECRET|REGISTRY|docker push' || true)"

if [ "$failures" -gt 0 ]; then
  echo "${failures} test(s) failed"
  exit 1
fi
echo "all build-image-arm64 tests passed"
