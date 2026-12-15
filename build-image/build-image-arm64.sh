#!/usr/bin/env bash
# Build the linux/arm64 half of a multi-arch image on a GitHub-hosted arm64 runner and write
# it to a file the in-cluster runner can push.
#
# The runner is natively arm64 (ubuntu-24.04-arm), so there is no QEMU and no emulated
# build: a Go, Node, Java or Python layer is built by running the real buildpack, or the
# Dockerfile's RUN steps, on arm64. The script refuses to run on any other architecture.
#
# This script holds no registry credential and pushes nothing. It writes
# OUTPUT_DIR/image.tar, a `docker save` archive of the one arm64 image, which the job
# uploads as a workflow artifact. push-arch-image.sh on the homelab runner pushes it to
# Harbor in-cluster and writes the multi-arch index. Harbor never receives a push from
# outside, and Cloudflare is never on the path.
#
# Buildpacks mode (default): `pack build --platform linux/arm64` against the local Docker
# daemon, with the same pinned Paketo builder and run image from buildpacks/images.yaml and
# the same --builder, --run-image, --buildpack and --env as build-image-buildpacks.sh.
# Dockerfile mode (--dockerfile): `docker build --platform linux/arm64` of the Dockerfile.
#
# Usage: build-image-arm64.sh [options] CONTEXT_DIR OUTPUT_DIR
#   CONTEXT_DIR      the application directory (buildpacks) or the build context (Dockerfile)
#   OUTPUT_DIR       the directory to write image.tar into (created when missing)
# Options:
#   --sha SHA              the commit the image is built from (required)
#   --builder NAME         the images.yaml entry of the builder (builder-java-tiny)
#   --run-image NAME       the images.yaml entry of the run image (run-tiny)
#   --env KEY=VALUE        a build-time variable for the buildpacks (repeatable)
#   --buildpack ID         a buildpack of the builder to run, in order (repeatable)
#   --dockerfile PATH      build this Dockerfile (relative to CONTEXT_DIR) with docker
#                          instead of buildpacks; --builder, --run-image, --env and
#                          --buildpack do not apply
#   --label KEY=VALUE      an image label (Dockerfile mode; repeatable)
# Env: PACK (pack), DOCKER (docker), IMAGES_FILE (buildpacks/images.yaml next to this
#   script), HOST_ARCH (the output of `uname -m`; the tests set it)
set -euo pipefail

BUILD_IMAGE_TOOL=build-image-arm64
# shellcheck source-path=SCRIPTDIR source=build-image-lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/build-image-lib.sh"

# require_arm64_host: this build is native, never emulated.
require_arm64_host() {
  case "${HOST_ARCH:-$(uname -m)}" in
    aarch64 | arm64) ;;
    *) die "this build runs natively on an arm64 host, not on ${HOST_ARCH:-$(uname -m)}" ;;
  esac
}

# resolve_buildpacks BUILDER BUILDPACKS: each id in BUILDPACKS (one per line) as id@version, the
# newest version of it the builder holds, as the amd64 build picks it (build-image-buildpacks.sh).
# A builder can hold several versions of one buildpack, and pack refuses a bare id then.
resolve_buildpacks() {
  local builder="$1" ids="$2" inspect id version
  [ -n "$ids" ] || return 0
  inspect="$("${PACK:-pack}" builder inspect "$builder" --output json)" || die "could not inspect ${builder}"
  while IFS= read -r id; do
    [ -n "$id" ] || continue
    version="$(jq -r --arg id "$id" '(.remote_info // .local_info // {}).buildpacks // []
      | map(select(.id == $id) | .version) | .[]' <<<"$inspect" | sort -V | tail -n 1)"
    [ -n "$version" ] || die "the builder has no version of buildpack ${id}"
    printf '%s@%s\n' "$id" "$version"
  done <<<"$ids"
}

# pack_args LOCAL_IMAGE CONTEXT BUILDER RUN_IMAGE BUILD_ENV BUILDPACKS: the `pack build`
# arguments as a JSON array; BUILD_ENV and BUILDPACKS hold one entry per line.
pack_args() {
  jq -cn --arg image "$1" --arg ctx "$2" --arg builder "$3" --arg run "$4" \
    --arg env "$5" --arg buildpacks "$6" '
    def lines(s): s | split("\n") | map(select(length > 0));
    ["build", $image, "--path", $ctx, "--builder", $builder, "--run-image", $run,
     "--platform", "linux/arm64", "--trust-builder", "--pull-policy", "if-not-present"]
    + (lines($env) | map(["--env", .]) | add // [])
    + (lines($buildpacks) | map(["--buildpack", .]) | add // [])'
}

# docker_args LOCAL_IMAGE CONTEXT DOCKERFILE LABELS: the `docker build` arguments as a JSON
# array; LABELS holds one KEY=VALUE per line.
docker_args() {
  jq -cn --arg image "$1" --arg ctx "$2" --arg file "$3" --arg labels "$4" '
    def lines(s): s | split("\n") | map(select(length > 0));
    ["build", "--platform", "linux/arm64", "--file", "\($ctx)/\($file)", "--tag", $image]
    + (lines($labels) | map(["--label", .]) | add // [])
    + [$ctx]'
}

main() {
  local sha="" builder_name="builder-java-tiny" run_name="run-tiny" build_env="" labels="" dockerfile=""
  local buildpacks=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --sha) sha="${2:?--sha needs a value}"; shift 2 ;;
      --builder) builder_name="${2:?--builder needs a value}"; shift 2 ;;
      --run-image) run_name="${2:?--run-image needs a value}"; shift 2 ;;
      --env)
        valid_env "${2:-}" || die "--env needs one-line KEY=VALUE with an upper-case KEY, got: ${2:-}"
        build_env+="${2}"$'\n'; shift 2 ;;
      --buildpack)
        valid_buildpack_id "${2:-}" || die "--buildpack needs a buildpack id, got: ${2:-}"
        buildpacks+="${2}"$'\n'; shift 2 ;;
      --dockerfile)
        valid_dockerfile "${2:-}" || die "--dockerfile needs a path inside the context, got: ${2:-}"
        dockerfile="$2"; shift 2 ;;
      --label)
        valid_label "${2:-}" || die "--label needs one-line KEY=VALUE, got: ${2:-}"
        labels+="${2}"$'\n'; shift 2 ;;
      --) shift; break ;;
      -*) die "unknown option: $1" ;;
      *) break ;;
    esac
  done
  [[ "$sha" =~ ^[0-9a-f]{40}$ ]] || die "--sha needs a full commit SHA, got: ${sha}"
  [ $# -eq 2 ] || die "usage: build-image-arm64.sh [options] CONTEXT_DIR OUTPUT_DIR"
  local context="$1" output="$2"
  [ -d "$context" ] || die "context directory not found: ${context}"
  if [ -n "$dockerfile" ]; then
    [ -f "${context}/${dockerfile}" ] || die "Dockerfile not found: ${context}/${dockerfile}"
    [ -z "${build_env}${buildpacks}" ] || die "--env and --buildpack apply to buildpacks builds, not --dockerfile"
  else
    [ -z "$labels" ] || die "--label applies to --dockerfile builds; the buildpacks set labels through --env BP_OCI_*"
  fi
  require_arm64_host

  local local_image="arm64-build/image:${sha}" args
  local cmd=()
  if [ -n "$dockerfile" ]; then
    args="$(docker_args "$local_image" "$context" "$dockerfile" "$labels")"
    echo "Building ${dockerfile} for linux/arm64 with docker"
    mapfile -t cmd < <(jq -r '.[]' <<<"$args")
    "${DOCKER:-docker}" "${cmd[@]}"
  else
    local here images_file builder run_image
    here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    images_file="${IMAGES_FILE:-${here}/buildpacks/images.yaml}"
    builder="$(pinned_image "$images_file" "$builder_name")" || exit 2
    run_image="$(pinned_image "$images_file" "$run_name")" || exit 2
    buildpacks="$(resolve_buildpacks "$builder" "$buildpacks")" || exit 2
    args="$(pack_args "$local_image" "$context" "$builder" "$run_image" "$build_env" "$buildpacks")"
    echo "Building for linux/arm64 with ${builder} on ${run_image}"
    mapfile -t cmd < <(jq -r '.[]' <<<"$args")
    "${PACK:-pack}" "${cmd[@]}"
  fi

  mkdir -p "$output"
  "${DOCKER:-docker}" save --output "${output}/image.tar" "$local_image"
  local platform
  platform="$(archive_platform "${output}/image.tar")" || exit 2
  if [ "$platform" != "linux/arm64" ]; then
    rm -f "${output}/image.tar"
    die "the build produced ${platform}, not linux/arm64"
  fi
  echo "wrote ${output}/image.tar (${platform})"
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  main "$@"
fi
