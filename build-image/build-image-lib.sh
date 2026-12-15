#!/usr/bin/env bash
# Shared parts of the image builds (build-image-buildpacks.sh, build-image-buildah.sh,
# build-image-arm64.sh and push-arch-image.sh): the digest pins, the tag plan per git ref, the registry
# parts of the build pod, and starting the pod with the build context on stdin.
#
# Sourced, never run. The sourcing script sets BUILD_IMAGE_TOOL to its own name for the
# error messages.

# die MESSAGE: print MESSAGE prefixed with the build tool's name and exit 2.
die() { echo "${BUILD_IMAGE_TOOL:-build-image}: $*" >&2; exit 2; }

# pinned_image FILE NAME: the image of the pin file entry NAME; fails when it has no digest.
pinned_image() {
  local file="$1" name="$2" ref
  ref="$(awk -v want="$name" '
    /^[[:space:]]*-[[:space:]]*name:/ { current = $NF }
    /^[[:space:]]*image:/ && current == want { print $NF; exit }
  ' "$file")"
  [ -n "$ref" ] || die "no image named ${name} in ${file}"
  case "$ref" in
    *@sha256:*) echo "$ref" ;;
    *) die "image ${name} in ${file} is not pinned by digest: ${ref}" ;;
  esac
}

# image_plan REPOSITORY SHA REF [ARCH_SUFFIX]: the image references to push, one per line,
# then a line "cache <ref>" and, on main, a line "previous <ref>". Main pushes
# :<sha><ARCH_SUFFIX> and :latest<ARCH_SUFFIX>; ARCH_SUFFIX defaults to -amd64, because the
# multi-arch index step (push-arch-image.sh) alone writes :<sha> and :latest, so no tag a
# release or Flux reads ever names a single-architecture image. An empty ARCH_SUFFIX is for
# an image that stays amd64 only and is pushed to :<sha> and :latest directly. Any other ref
# pushes only :branch-<sha>, which is never an index and never moves a tag main uses. Each
# ref keeps its own build cache image, <repository>-buildcache:<ref>.
image_plan() {
  local repo="$1" sha="$2" ref="$3" suffix="${4--amd64}"
  [[ "$sha" =~ ^[0-9a-f]{40}$ ]] || die "--sha needs a full commit SHA, got: ${sha}"
  [[ "$suffix" =~ ^(-[a-z0-9]+)?$ ]] || die "the architecture tag suffix must be empty or like -amd64, got: ${suffix}"
  if [ "$ref" = "refs/heads/main" ]; then
    printf '%s\n' "${repo}:${sha}${suffix}" "${repo}:latest${suffix}" "cache ${repo}-buildcache:main" "previous ${repo}:latest${suffix}"
    return
  fi
  # A tag holds at most 128 characters from [A-Za-z0-9_.-].
  local name="${ref#refs/heads/}"
  name="${name//[^A-Za-z0-9_.-]/-}"
  printf '%s\n' "${repo}:branch-${sha}" "cache ${repo}-buildcache:branch-${name:0:120}"
}

# valid_env KEY=VALUE: true when KEY can be a /platform/env file name and a variable
# name, and the whole pair is one line (BUILD_ENV carries one pair per line).
valid_env() {
  [[ "$1" =~ ^[A-Z_][A-Z0-9_]*= ]] && [[ "$1" != *$'\n'* ]]
}

# valid_buildpack_id ID: true when ID is a buildpack id (letters, digits, . _ - and /).
valid_buildpack_id() {
  [[ "$1" =~ ^[A-Za-z0-9][A-Za-z0-9._/-]*$ ]]
}

# valid_label KEY=VALUE: true when KEY is a label key (letters, digits, . _ - /) and the
# whole pair is one line.
valid_label() {
  [[ "$1" =~ ^[A-Za-z0-9][A-Za-z0-9._/-]*= ]] && [[ "$1" != *$'\n'* ]]
}

# valid_dockerfile PATH: true when PATH is a relative path that stays in the context.
valid_dockerfile() {
  [[ -n "$1" && "$1" != /* && "/$1/" != */../* && "$1" != *$'\n'* ]]
}

# archive_platform ARCHIVE: the "os/architecture" of the one image in a `docker save`
# archive, read from its manifest.json and the image config that names; fails (exit 2)
# unless the archive holds exactly one image. Sourcing scripts need jq and tar.
archive_platform() {
  local archive="$1" manifest config
  [ -f "$archive" ] || die "image archive not found: ${archive}"
  manifest="$(tar -xOf "$archive" manifest.json 2>/dev/null)" || die "${archive} has no manifest.json: not a docker save archive"
  [ "$(jq 'length' <<<"$manifest" 2>/dev/null)" = 1 ] || die "${archive} must hold exactly one image"
  config="$(jq -r '.[0].Config' <<<"$manifest")"
  tar -xOf "$archive" "$config" 2>/dev/null | jq -er '"\(.os)/\(.architecture)"' \
    || die "${archive}: cannot read the image config ${config}"
}

# The jq helper both pod specs use: scratch(name), an emptyDir volume.
# shellcheck disable=SC2034 # used by the sourcing scripts
POD_JQ_DEFS='def scratch(name): {name: name, emptyDir: {}};'

# pod_parts REGISTRY REGISTRY_HOST_IP PUSH_SECRET: a JSON object with the parts every
# build pod shares. base: the pod skeleton (never restarted, no service account token,
# the host alias to Harbor at the in-cluster Gateway address), which a script merges
# its own spec into with `*`; volume and mount: the push credentials, whose config.json
# the build reads at /docker-config.
pod_parts() {
  jq -cn --arg registry "$1" --arg ip "$2" --arg secret "$3" '{
    base: {apiVersion: "v1", spec: {
      restartPolicy: "Never",
      automountServiceAccountToken: false,
      hostAliases: [{ip: $ip, hostnames: [$registry]}]
    }},
    volume: {name: "docker-config", secret: {secretName: $secret,
      items: [{key: "config.json", path: "config.json"}]}},
    mount: {name: "docker-config", mountPath: "/docker-config", readOnly: true}
  }'
}

# run_build_pod POD IMAGE OVERRIDES CONTEXT_DIR: start the build pod from IMAGE with the
# pod spec OVERRIDES, stream CONTEXT_DIR to it as a gzipped tar on stdin, follow its
# output and remove it when it ends. Env: NAMESPACE (arc-runners), KUBECTL (kubectl).
run_build_pod() {
  local pod="$1" image="$2" overrides="$3" context="$4"
  # The first pull of the build image can take minutes; the pod-running timeout is only
  # a safety net.
  tar -C "$context" -czf - . | "${KUBECTL:-kubectl}" run "$pod" \
    --rm -i --restart=Never --namespace="${NAMESPACE:-arc-runners}" \
    --pod-running-timeout=10m --image="$image" --overrides="$overrides"
}
