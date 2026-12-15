#!/usr/bin/env bash
# Push the arm64 half of an image to Harbor and write the multi-arch index, on the homelab
# runner (in-cluster; Harbor never receives a push from outside).
#
# The arm64 half is the image.tar that build-image-arm64.sh wrote on a GitHub-hosted arm64
# runner and the job carried here as a workflow artifact. The amd64 half is already in the
# registry as <repository>:<sha>-amd64 (build-image-buildpacks.sh and build-image-buildah.sh
# push it). This script:
#   1. checks, before it pushes anything, that the archive is linux/arm64 and that the
#      amd64 half exists and is linux/amd64: there is no amd64-only fallback, so a missing
#      or mislabeled half fails the build and with it the component's release;
#   2. pushes the archive to <repository>:<sha>-arm64 and checks the pushed platform;
#   3. writes the index of the two halves (by digest) to <repository>:<sha>-index, checks
#      that it lists exactly linux/amd64 and linux/arm64;
#   4. only then points :<sha> and :latest at it. These two tags are written by this
#      step alone, so none of them ever names a single-architecture image.
# Only main builds an index; a branch build is amd64 only and keeps :branch-<sha>.
#
# Usage: push-arch-image.sh --sha SHA --ref REF --archive-sha256 HEX ARCHIVE REPOSITORY
#   --archive-sha256  the sha256 the hosted job computed over the archive before it uploaded it:
#                this script hashes the archive it received and fails on a mismatch, before it
#                reads or writes the registry, so a changed artifact is never pushed
#   ARCHIVE      the image.tar of build-image-arm64.sh
#   REPOSITORY   the image repository, e.g. <registry>/project/app
# Env: CRANE (crane), already logged in to the registry. Every call passes --insecure: the
#   in-cluster Gateway terminates TLS with a certificate crane does not verify.
set -euo pipefail

BUILD_IMAGE_TOOL=push-arch-image
# shellcheck source-path=SCRIPTDIR source=build-image-lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/build-image-lib.sh"

# crane ARGS...: the registry client, always insecure (see the header).
crane() { command "${CRANE:-crane}" "$@" --insecure; }

# image_platform REF: "os/architecture" of the image REF's config, from the registry.
image_platform() {
  crane config "$1" | jq -er '"\(.os)/\(.architecture)"'
}

# require_half REF WANT: REF exists in the registry and is the platform WANT.
require_half() {
  local ref="$1" want="$2" got
  crane manifest "$ref" >/dev/null 2>&1 || die "${ref} not found: the ${want#linux/} half must exist before the index (no ${want#linux/}-only fallback)"
  got="$(image_platform "$ref")" || die "cannot read the platform of ${ref}"
  [ "$got" = "$want" ] || die "${ref} is ${got}, not ${want}"
}

# index_platforms REF: the platforms an index lists, sorted, one per line; fails unless
# REF is an index.
index_platforms() {
  crane manifest "$1" | jq -er '
    if (.manifests // null) == null then error("not an index") else . end
    | [.manifests[] | "\(.platform.os)/\(.platform.architecture)"] | sort | .[]'
}

# verify_archive ARCHIVE WANT: the archive hashes to WANT (the hosted job's sha256).
verify_archive() {
  local archive="$1" want="$2" got
  [[ "$want" =~ ^[0-9a-f]{64}$ ]] || die "--archive-sha256 needs a sha256, got: ${want:-<none>}"
  [ -f "$archive" ] || die "${archive} not found"
  got="$(sha256sum "$archive" | cut -d' ' -f1)"
  [ "$got" = "$want" ] || die "${archive} hashes to ${got}, not the ${want} the build job reported: the artifact changed in transit"
}

main() {
  local sha="" ref="" want_sum=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --sha) sha="${2:?--sha needs a value}"; shift 2 ;;
      --ref) ref="${2:?--ref needs a value}"; shift 2 ;;
      --archive-sha256) want_sum="${2:?--archive-sha256 needs a value}"; shift 2 ;;
      --) shift; break ;;
      -*) die "unknown option: $1" ;;
      *) break ;;
    esac
  done
  [[ "$sha" =~ ^[0-9a-f]{40}$ ]] || die "--sha needs a full commit SHA, got: ${sha}"
  [ "$ref" = "refs/heads/main" ] || die "only main builds a multi-arch index, got ref: ${ref:-<none>}"
  [ $# -eq 2 ] || die "usage: push-arch-image.sh --sha SHA --ref REF --archive-sha256 SHA256 ARCHIVE REPOSITORY"
  local archive="$1" repo="$2"
  [ -n "$repo" ] || die "REPOSITORY is empty"
  verify_archive "$archive" "$want_sum"

  local platform
  platform="$(archive_platform "$archive")" || exit 2
  [ "$platform" = "linux/arm64" ] || die "${archive} is ${platform}, not linux/arm64"
  local amd64="${repo}:${sha}-amd64" arm64="${repo}:${sha}-arm64" pending="${repo}:${sha}-index"
  require_half "$amd64" linux/amd64

  echo "Pushing ${archive} -> ${arm64}"
  crane push "$archive" "$arm64"
  require_half "$arm64" linux/arm64

  local amd64_digest arm64_digest
  amd64_digest="$(crane digest "$amd64")"
  arm64_digest="$(crane digest "$arm64")"
  echo "Writing the index of ${repo}@${amd64_digest} and ${repo}@${arm64_digest}"
  crane index append -t "$pending" -m "${repo}@${amd64_digest}" -m "${repo}@${arm64_digest}"

  local got
  got="$(index_platforms "$pending" | paste -sd' ')" || die "${pending} is not an index"
  [ "$got" = "linux/amd64 linux/arm64" ] || die "the index lists [${got}], want [linux/amd64 linux/arm64]"

  crane tag "$pending" "$sha"
  crane tag "$pending" latest
  echo "index ${repo}@$(crane digest "${repo}:${sha}") (${repo}:${sha} and ${repo}:latest)"
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  main "$@"
fi
