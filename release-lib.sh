#!/usr/bin/env bash
# Shared helpers for release candidates, promotion, and signing. Sourced, never run.
#
# The single copy for every Kubemoot repository. A workflow reaches it through
# $RELEASE_LIB, which the release-candidate-version and setup actions of this repository
# export; tests/test-release-lib.sh covers it.
#
# Versions: every push to main builds X.Y.Z-rc.N; a promotion tags the candidate's
# commit with the final <prefix>X.Y.Z. A tag is "<prefix><version>", for example
# agent-runtime-v0.342.32-rc.3 or v0.5.0.

# rl_is_rc VERSION: true when VERSION is a release candidate X.Y.Z-rc.N.
rl_is_rc() {
  [[ "$1" =~ ^[0-9]+\.[0-9]+\.[0-9]+-rc\.[0-9]+$ ]]
}

# rl_is_final VERSION: true when VERSION is a final X.Y.Z.
rl_is_final() {
  [[ "$1" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
}

# rl_final_of VERSION: X.Y.Z-rc.N -> X.Y.Z (a final version is returned unchanged).
rl_final_of() {
  printf '%s\n' "${1%-rc.*}"
}

# rl_hold_zero_major VERSION LAST_FINAL ALLOW_MAJOR: keeps a 0.x project at major 0.
# While the last final version (X.Y.Z; empty when none, which counts as 0.0.0) has
# major 0, a candidate that a breaking change bumped to a higher major becomes the next
# minor, 0.(Y+1).0-rc.N, the semver convention for 0.x. Leaving 0.x is a deliberate
# maintainer step (ALLOW_MAJOR=true), never the effect of a commit message. From 1.0
# on, and for anything that is not a candidate, VERSION is printed unchanged. A
# LAST_FINAL that is not X.Y.Z fails, so a bad base never picks a version.
rl_hold_zero_major() {
  local version="$1" last="${2:-0.0.0}" allow="$3"
  if ! rl_is_final "$last"; then
    echo "ERROR: last final version [${last}] is not X.Y.Z" >&2
    return 1
  fi
  local last_major last_minor
  IFS=. read -r last_major last_minor _ <<<"$last"
  if [ "$allow" = "true" ] || ! rl_is_rc "$version" \
    || [ "$((10#${last_major}))" -ne 0 ] || [ "${version%%.*}" = "0" ]; then
    printf '%s\n' "$version"
    return
  fi
  printf '0.%s.0-rc.%s\n' "$((10#${last_minor} + 1))" "${version##*-rc.}"
}

# rl_held_version PREFIX VERSION ALLOW_MAJOR [COMMIT]: rl_hold_zero_major against the
# component's last final <prefix>X.Y.Z tag reachable from COMMIT (default HEAD). An
# empty VERSION fails: semantic-version computed nothing.
rl_held_version() {
  local prefix="$1" version="$2" allow="$3" commit="${4:-HEAD}" last
  if [ -z "$version" ]; then
    echo "ERROR: no version computed for ${prefix}" >&2
    return 1
  fi
  last="$(rl_latest_final "$prefix" "$commit")"
  rl_hold_zero_major "$version" "${last#"${prefix}"}" "$allow"
}

# rl_release_needed PREFIX VERSION CHANGED FORCE: prints release_created=true|false for
# $GITHUB_OUTPUT (the reason goes to stderr). X.Y.Z-rc.N is built only while X.Y.Z is
# not yet promoted: a run on a promoted commit computes X.Y.Z-rc.0 of the final and
# must not release it.
rl_release_needed() {
  local prefix="$1" version="$2" changed="$3" force="$4"
  if ! rl_is_rc "$version"; then
    echo "Skipping: ${version} is not a release-candidate version" >&2
    echo "release_created=false"
  elif rl_tag_exists "${prefix}$(rl_final_of "$version")"; then
    echo "Skipping: ${prefix}$(rl_final_of "$version") is already a promoted release" >&2
    echo "release_created=false"
  elif [ "$changed" = "true" ] || [ "$force" = "true" ]; then
    echo "Will create release candidate ${prefix}${version}" >&2
    echo "release_created=true"
  else
    echo "Skipping: no commits since the last release" >&2
    echo "release_created=false"
  fi
}

# rl_free_rc PREFIX VERSION FORCE [COMMIT]: the candidate version to build from the
# VERSION computed from the commits, so that no two candidates share a version and a new
# candidate sorts above every earlier candidate of its X.Y.Z, on any branch. A forced
# rebuild (FORCE=true, for example for content from another repository) of an unchanged
# commit gets the next free rc.N, and one of a commit whose X.Y.Z is promoted starts
# X.Y.(Z+1)-rc.0 (if that is promoted too, rl_release_needed skips it). Without FORCE, a
# re-run on the commit that already carries <prefix>VERSION keeps VERSION, even when a
# later forced rebuild of that commit took a higher rc.N. A VERSION that is not a
# candidate is printed unchanged. Two runs of one prefix must not overlap (a workflow
# concurrency group), or both can pick the same free rc.N.
rl_free_rc() {
  local prefix="$1" version="$2" force="$3" commit="${4:-HEAD}" base n highest
  if ! rl_is_rc "$version"; then
    printf '%s\n' "$version"
    return
  fi
  base="$(rl_final_of "$version")"
  n="$((10#${version##*-rc.}))"
  if [ "$force" = "true" ] && rl_tag_exists "${prefix}${base}"; then
    base="$(rl_next_patch "$base")"
    n=0
  elif [ "$force" != "true" ] && rl_tag_at "${prefix}${version}" "$commit"; then
    printf '%s\n' "$version"
    return
  fi
  highest="$(rl_rc_tags "$prefix" "$base" | tail -n 1)"
  if [ -n "$highest" ] && [ "$n" -le "$((10#${highest##*-rc.}))" ]; then
    n="$((10#${highest##*-rc.} + 1))"
  fi
  printf '%s-rc.%s\n' "$base" "$n"
}

# rl_next_patch X.Y.Z: X.Y.(Z+1).
rl_next_patch() {
  local major minor patch
  IFS=. read -r major minor patch <<<"$1"
  printf '%s.%s.%s\n' "$major" "$minor" "$((10#${patch} + 1))"
}

# rl_tag_at TAG COMMIT: true when TAG exists and points at COMMIT.
rl_tag_at() {
  rl_tag_exists "$1" && [ "$(git rev-parse "$1^{commit}")" = "$(git rev-parse "$2^{commit}")" ]
}

# rl_rc_tags PREFIX VERSION_GLOB [COMMIT]: the <prefix>X.Y.Z-rc.N tags whose X.Y.Z
# matches VERSION_GLOB (a git glob such as "0.4.0" or "[0-9]*"), lowest first (sort -V
# orders rc.10 above rc.9). With COMMIT, only the tags reachable from it; without, all.
rl_rc_tags() {
  local prefix="$1" glob="$2" commit="${3:-}" merged=()
  if [ -n "$commit" ]; then
    merged=(--merged "$commit")
  fi
  git tag "${merged[@]}" --list "${prefix}${glob}-rc.*" \
    | grep -E "^${prefix}[0-9]+\.[0-9]+\.[0-9]+-rc\.[0-9]+$" | sort -V || true
}

# rl_tag_exists TAG: true when the tag exists locally (the caller fetched tags).
rl_tag_exists() {
  git rev-parse -q --verify "refs/tags/$1" >/dev/null
}

# rl_latest_rc PREFIX COMMIT: the highest <prefix>X.Y.Z-rc.N tag reachable from
# COMMIT, or nothing. sort -V orders rc.10 above rc.9 within the candidate tags.
rl_latest_rc() {
  rl_rc_tags "$1" "[0-9]*" "$2" | tail -n 1
}

# rl_latest_final PREFIX COMMIT [EXCLUDE]: the highest final <prefix>X.Y.Z tag
# reachable from COMMIT, other than EXCLUDE, or nothing.
rl_latest_final() {
  local prefix="$1" commit="$2" exclude="${3:-}"
  git tag --merged "$commit" --list "${prefix}[0-9]*" \
    | grep -E "^${prefix}[0-9]+\.[0-9]+\.[0-9]+$" \
    | grep -vxF -- "${exclude:-/}" \
    | sort -V | tail -n 1 || true
}

# rl_commit_bump RANGE [PATH...]: the largest bump the conventional commits in RANGE
# (a git revision range such as v1.2.0..HEAD; merges skipped) ask for, limited to commits
# that touch PATH when given: major, minor, patch, or none when no commit qualifies.
# feat! / fix! (any type with !) or a BREAKING CHANGE footer is major, feat is minor,
# every other commit (fix, docs, chore, refactor, or no conventional type) is a patch.
rl_commit_bump() {
  local range="$1" entry subject body bump=none
  local breaking='^[a-z]+(\([^)]*\))?!:' feature='^feat(\([^)]*\))?:'
  shift
  local paths=()
  [ "$#" -eq 0 ] || paths=(-- "$@")
  while IFS= read -r -d $'\x1e' entry; do
    [ -n "${entry//[$'\n ']/}" ] || continue
    subject="${entry%%$'\x1f'*}"
    subject="${subject#"${subject%%[![:space:]]*}"}"
    body="${entry#*$'\x1f'}"
    if [[ "$subject" =~ $breaking ]] || grep -qE '^BREAKING[ -]CHANGE(:| )' <<<"$body"; then
      printf 'major\n'
      return
    elif [[ "$subject" =~ $feature ]]; then
      bump=minor
    elif [ "$bump" = none ]; then
      bump="patch"
    fi
  done < <(git log --no-merges --format='%s%x1f%b%x1e' "$range" "${paths[@]}")
  printf '%s\n' "$bump"
}

# rl_bump_version X.Y.Z BUMP: the version one bump (major, minor, patch) past it.
rl_bump_version() {
  local major minor patch
  IFS=. read -r major minor patch <<<"$1"
  case "$2" in
    major) printf '%s.0.0\n' "$((10#${major} + 1))" ;;
    minor) printf '%s.%s.0\n' "$((10#${major}))" "$((10#${minor} + 1))" ;;
    patch) printf '%s.%s.%s\n' "$((10#${major}))" "$((10#${minor}))" "$((10#${patch} + 1))" ;;
    *) echo "ERROR: [$2] is not a bump" >&2; return 1 ;;
  esac
}

# rl_next_chart_version PREFIX COMMIT ALLOW_MAJOR FIRST [PATH...]: the next release
# candidate of a chart, from the conventional commits like every other component. The
# target X.Y.Z is one bump past the last final <prefix>X.Y.Z tag reachable from COMMIT
# (the largest bump of the commits since it that touch PATH, a patch when none do, since
# a rebuild then carries new image pins), held at major 0 unless ALLOW_MAJOR=true
# (rl_hold_zero_major). The candidate is X.Y.Z-rc.N with N one past the highest existing
# candidate of that X.Y.Z (any branch), rc.0 for a new target, so a target counts up
# until it is published and then the next bump is computed from the commits after it.
# With no final yet, the target is the X.Y.Z of the latest candidate reachable from
# COMMIT, or FIRST's X.Y.Z when there is none (an error when FIRST is empty).
rl_next_chart_version() {
  local prefix="$1" commit="$2" allow="$3" first="${4:-}" last base bump highest n=0
  shift 4
  last="$(rl_latest_final "$prefix" "$commit")"
  if [ -n "$last" ]; then
    last="${last#"$prefix"}"
    bump="$(rl_commit_bump "${prefix}${last}..${commit}" "$@")"
    [ "$bump" != none ] || bump="patch"
    base="$(rl_bump_version "$last" "$bump")"
    base="$(rl_hold_zero_major "${base}-rc.0" "$last" "$allow")" || return 1
    base="$(rl_final_of "$base")"
  elif highest="$(rl_latest_rc "$prefix" "$commit")" && [ -n "$highest" ]; then
    base="$(rl_final_of "${highest#"$prefix"}")"
  elif rl_is_version "$first"; then
    base="$(rl_final_of "$first")"
  else
    echo "ERROR: no final ${prefix}X.Y.Z tag reachable from ${commit} and no first version to start from" >&2
    return 1
  fi
  highest="$(rl_rc_tags "$prefix" "$base" | tail -n 1)"
  [ -z "$highest" ] || n="$((10#${highest##*-rc.} + 1))"
  printf '%s-rc.%s\n' "$base" "$n"
}

# rl_is_version VERSION: true when VERSION is a final X.Y.Z or a candidate X.Y.Z-rc.N.
rl_is_version() {
  rl_is_final "$1" || rl_is_rc "$1"
}

# rl_stamp_chart CHART_DIR VERSION [APP_VERSION]: writes the version a build computed
# from the tags into CHART_DIR/Chart.yaml before the chart is packaged. Git holds
# 0.0.0; the build stamps its own copy and never commits it. Sets the top-level version
# to VERSION and appVersion to APP_VERSION (default VERSION), adding appVersion right
# after version when the chart has none; a chart whose images default their tag to
# .Chart.AppVersion needs nothing else. Indented version keys (dependencies) are left
# alone, and a comment on a stamped line is dropped. Both versions must be X.Y.Z or
# X.Y.Z-rc.N, and the chart needs exactly one top-level version and LF line endings;
# a refused stamp leaves the file unchanged.
rl_stamp_chart() {
  local dir="${1:-}" version="${2:-}" app="${3:-${2:-}}" chart="${1:-}/Chart.yaml" stamped
  if [ ! -f "$chart" ]; then
    echo "ERROR: no Chart.yaml in [${dir}]" >&2
    return 1
  fi
  if ! rl_is_version "$version" || ! rl_is_version "$app"; then
    echo "ERROR: chart version [${version}] and app version [${app}] must be X.Y.Z or X.Y.Z-rc.N" >&2
    return 1
  fi
  if [ "$(grep -c '^version:' "$chart")" -ne 1 ]; then
    echo "ERROR: ${chart} needs exactly one top-level version" >&2
    return 1
  fi
  if grep -q $'\r' "$chart"; then
    echo "ERROR: ${chart} has CRLF line endings" >&2
    return 1
  fi
  stamped="$(awk -v version="$version" -v app="$app" \
    -v has_app="$(grep -c '^appVersion:' "$chart")" '
    /^appVersion:/ { print "appVersion: " app; next }
    /^version:/ { print "version: " version; if (!has_app) print "appVersion: " app; next }
    { print }
  ' "$chart")" || return 1
  printf '%s\n' "$stamped" > "$chart"
  echo "Stamped ${chart}: version ${version}, appVersion ${app}" >&2
}

# Image pins. A values file in git references another repository's image with the tag
# 0.0.0 (name:0.0.0, or registry/path/name:0.0.0, bare or quoted); the build stamps the
# tag, so no version of that image is typed in git either.
RL_IMAGE_BEFORE="(^|[\"' /])"
RL_IMAGE_AFTER="([\"' ]|$)"

# rl_image_placeholders FILE: the names of the images FILE references with the tag
# 0.0.0, sorted, each once; nothing when there are none.
rl_image_placeholders() {
  if [ ! -f "${1:-}" ]; then
    echo "ERROR: no file [${1:-}]" >&2
    return 1
  fi
  { grep -oE "${RL_IMAGE_BEFORE}[a-z0-9][a-z0-9._-]*:0\.0\.0${RL_IMAGE_AFTER}" "$1" || true; } \
    | sed -E "s/^[\"' \/]//; s/:0\.0\.0.*$//" | sort -u
}

# rl_image_tag FILE NAME: the one tag FILE gives image NAME (any tag but 0.0.0). Fails
# when FILE has no such reference, or pins NAME with two different tags.
rl_image_tag() {
  local file="$1" name="$2" tags
  tags="$({ grep -oE "${RL_IMAGE_BEFORE}${name//./\\.}:[A-Za-z0-9._-]+" "$file" || true; } \
    | sed -E 's/^.*://' | grep -vxF 0.0.0 | sort -u)"
  if [ -z "$tags" ] || [ "$(wc -l <<<"$tags")" -ne 1 ]; then
    echo "ERROR: ${file} needs exactly one tag for image ${name}, has [${tags//$'\n'/ }]" >&2
    return 1
  fi
  printf '%s\n' "$tags"
}

# rl_stamp_image FILE NAME VERSION: writes VERSION as the tag of every NAME:0.0.0 image
# reference in FILE. VERSION must be X.Y.Z or X.Y.Z-rc.N. A FILE without a NAME:0.0.0
# reference is refused, so a typed version or a renamed image fails the build instead
# of shipping unstamped; a refused stamp leaves FILE unchanged.
rl_stamp_image() {
  local file="${1:-}" name="${2:-}" version="${3:-}" stamped
  if ! [[ "$name" =~ ^[a-z0-9][a-z0-9._-]*$ ]]; then
    echo "ERROR: [${name}] is not an image name" >&2
    return 1
  fi
  if ! rl_is_version "$version"; then
    echo "ERROR: image tag [${version}] must be X.Y.Z or X.Y.Z-rc.N" >&2
    return 1
  fi
  if ! rl_image_placeholders "$file" | grep -qxF -- "$name"; then
    echo "ERROR: [${file}] has no ${name}:0.0.0 image to stamp" >&2
    return 1
  fi
  stamped="$(sed -E "s#${RL_IMAGE_BEFORE}${name//./\\.}:0\.0\.0${RL_IMAGE_AFTER}#\1${name}:${version}\2#g" "$file")" \
    || return 1
  printf '%s\n' "$stamped" > "$file"
  echo "Stamped ${file}: ${name}:${version}" >&2
}

# rl_latest_remote_final REMOTE PREFIX: the highest final <prefix>X.Y.Z tag of the
# repository at REMOTE (a URL or a path), read with git ls-remote. Fails when REMOTE
# cannot be read or has no final tag with that prefix.
rl_latest_remote_final() {
  local remote="${1:-}" prefix="${2:-}" shown tags latest
  shown="$(sed -E 's#//[^/@]*@#//#' <<<"$remote")"
  if [ -z "$remote" ] || [ -z "$prefix" ]; then
    echo "ERROR: a remote and a tag prefix are required" >&2
    return 1
  fi
  if ! tags="$(git ls-remote --tags --refs "$remote" 2>/dev/null)"; then
    echo "ERROR: cannot read the tags of ${shown}" >&2
    return 1
  fi
  latest="$(awk '{ sub("^refs/tags/", "", $2); print $2 }' <<<"$tags" \
    | grep -E "^${prefix}[0-9]+\.[0-9]+\.[0-9]+$" | sort -V | tail -n 1 || true)"
  if [ -z "$latest" ]; then
    echo "ERROR: ${shown} has no final ${prefix}X.Y.Z tag" >&2
    return 1
  fi
  printf '%s\n' "$latest"
}

# rl_stamp_images_with FILE RESOLVER [ARGS...]: stamps every NAME:0.0.0 image in FILE
# with the tag `RESOLVER ARGS... NAME` prints. Every tag is resolved before FILE changes,
# so a name that cannot be resolved leaves FILE as it was. Prints "NAME TAG" per image.
rl_stamp_images_with() {
  local file="$1" resolver="$2" names name tag work pin
  shift 2
  names="$(rl_image_placeholders "$file")" || return 1
  local pins=()
  for name in $names; do
    tag="$("$resolver" "$@" "$name")" || return 1
    pins+=("${name} ${tag}")
  done
  work="$(mktemp)"
  cp "$file" "$work"
  for pin in "${pins[@]}"; do
    if ! rl_stamp_image "$work" "${pin% *}" "${pin#* }"; then
      rm -f "$work"
      return 1
    fi
  done
  cat "$work" > "$file"
  rm -f "$work"
  [ "${#pins[@]}" -eq 0 ] || printf '%s\n' "${pins[@]}"
}

_rl_remote_final_of() {
  local tag
  tag="$(rl_latest_remote_final "$1" "${2}-v")" || return 1
  printf '%s\n' "${tag#"${2}-v"}"
}

# rl_stamp_remote_images FILE REMOTE: stamps every NAME:0.0.0 image in FILE with the
# version of the latest final NAME-vX.Y.Z tag of the repository at REMOTE, so a chart
# pins only released images of another repository (Kubemoot's component images in a
# crew chart) and git holds none of their versions. Prints "NAME VERSION" per image; a
# file without placeholders is left alone.
rl_stamp_remote_images() {
  rl_stamp_images_with "$1" _rl_remote_final_of "$2"
}

# rl_latest_remote_candidate REMOTE PREFIX: the newest candidate <prefix>X.Y.Z-rc.N or
# final <prefix>X.Y.Z tag of the repository at REMOTE, read with git ls-remote. Tags are
# ordered by X.Y.Z first, then a final above every rc of the same X.Y.Z, then by rc.N as
# a number. sort -V alone puts 0.21.0-rc.1 above 0.21.0, so the key is built by hand.
# Fails when REMOTE cannot be read or holds no such tag.
rl_latest_remote_candidate() {
  local remote="${1:-}" prefix="${2:-}" shown tags latest
  shown="$(sed -E 's#//[^/@]*@#//#' <<<"$remote")"
  if [ -z "$remote" ] || [ -z "$prefix" ]; then
    echo "ERROR: a remote and a tag prefix are required" >&2
    return 1
  fi
  if ! tags="$(git ls-remote --tags --refs "$remote" 2>/dev/null)"; then
    echo "ERROR: cannot read the tags of ${shown}" >&2
    return 1
  fi
  latest="$(awk '{ sub("^refs/tags/", "", $2); print $2 }' <<<"$tags" \
    | grep -E "^${prefix}[0-9]+\.[0-9]+\.[0-9]+(-rc\.[0-9]+)?$" \
    | sed -E "s/^${prefix}([0-9]+)\.([0-9]+)\.([0-9]+)-rc\.([0-9]+)$/\1 \2 \3 0 \4 &/; \
      t; s/^${prefix}([0-9]+)\.([0-9]+)\.([0-9]+)$/\1 \2 \3 1 0 &/" \
    | sort -k1,1n -k2,2n -k3,3n -k4,4n -k5,5n | tail -n 1 | awk '{ print $6 }' || true)"
  if [ -z "$latest" ]; then
    echo "ERROR: ${shown} has no ${prefix}X.Y.Z or ${prefix}X.Y.Z-rc.N tag" >&2
    return 1
  fi
  printf '%s\n' "$latest"
}

_rl_remote_candidate_of() {
  local tag
  tag="$(rl_latest_remote_candidate "$1" "${2}-v")" || return 1
  printf '%s\n' "${tag#"${2}-v"}"
}

# rl_stamp_remote_candidate_images FILE REMOTE: stamps every NAME:0.0.0 image in FILE
# with the newest candidate of NAME at REMOTE (rl_latest_remote_candidate: the final
# once it exists), for a candidate chart that runs the images the candidate of the other
# repository runs. Prints "NAME VERSION" per image; resolves all before changing FILE.
rl_stamp_remote_candidate_images() {
  rl_stamp_images_with "$1" _rl_remote_candidate_of "$2"
}

# rl_rc_image_pins FILE: "NAME TAG" for each image FILE pins with a candidate tag
# X.Y.Z-rc.N, sorted, each once; nothing when there are none.
rl_rc_image_pins() {
  if [ ! -f "${1:-}" ]; then
    echo "ERROR: no file [${1:-}]" >&2
    return 1
  fi
  { grep -oE "${RL_IMAGE_BEFORE}[a-z0-9][a-z0-9._-]*:[0-9]+\.[0-9]+\.[0-9]+-rc\.[0-9]+${RL_IMAGE_AFTER}" "$1" || true; } \
    | sed -E "s/^[\"' \/]//; s/[\"' ]\$//; s/:/ /" | sort -u
}

# rl_rc_pin_final REMOTE REGISTRY NAME RC_VERSION: maps one candidate pin to its final.
# Prints X.Y.Z when the tag NAME-vX.Y.Z exists at REMOTE and the digest of
# REGISTRY/NAME:RC_VERSION equals the digest of REGISTRY/NAME:X.Y.Z, which proves the
# final is the image the candidate ran. Refuses (status 1, reason on stderr) when the
# final tag is missing, a digest cannot be read, or the digests differ. The digest comes
# from $RL_DIGEST_CMD (default "crane digest --insecure") run with the image reference;
# run it where the registry is reachable (an in-cluster runner), never from a dev host.
rl_rc_pin_final() {
  local remote="${1:-}" registry="${2:-}" name="${3:-}" rc="${4:-}" final tags rc_digest final_digest
  local digest_cmd="${RL_DIGEST_CMD:-crane digest --insecure}"
  if [ -z "$remote" ] || [ -z "$registry" ] || ! rl_is_rc "$rc" \
    || ! [[ "$name" =~ ^[a-z0-9][a-z0-9._-]*$ ]]; then
    echo "ERROR: a remote, a registry, an image name and an X.Y.Z-rc.N version are required, got [${name}] [${rc}]" >&2
    return 1
  fi
  final="$(rl_final_of "$rc")"
  if ! tags="$(git ls-remote --tags --refs "$remote" "refs/tags/${name}-v${final}" 2>/dev/null)"; then
    echo "ERROR: cannot read the tags of the Kubemoot repository" >&2
    return 1
  fi
  if [ -z "$tags" ]; then
    echo "ERROR: ${name}:${rc} has no final: tag ${name}-v${final} does not exist; publish Kubemoot first" >&2
    return 1
  fi
  # shellcheck disable=SC2086 # the command is a word list on purpose
  if ! rc_digest="$($digest_cmd "${registry}/${name}:${rc}" 2>/dev/null)" || [ -z "$rc_digest" ]; then
    echo "ERROR: cannot read the digest of ${registry}/${name}:${rc}" >&2
    return 1
  fi
  # shellcheck disable=SC2086
  if ! final_digest="$($digest_cmd "${registry}/${name}:${final}" 2>/dev/null)" || [ -z "$final_digest" ]; then
    echo "ERROR: cannot read the digest of ${registry}/${name}:${final}" >&2
    return 1
  fi
  if [ "$rc_digest" != "$final_digest" ]; then
    echo "ERROR: ${name}:${final} (${final_digest}) is not the image ${name}:${rc} (${rc_digest}) the candidate ran; rebuild the crew candidate with force so it takes the final" >&2
    return 1
  fi
  printf '%s\n' "$final"
}

# rl_map_rc_images FILE REMOTE REGISTRY: rewrites every NAME:X.Y.Z-rc.N image in FILE to
# NAME:X.Y.Z after rl_rc_pin_final accepts it, for a published chart that pins finals
# only. Every pin is checked before FILE changes, so one refusal leaves it as it was and
# every refusal is reported. Prints "NAME RC FINAL" per image; a file with no candidate
# pins is left alone.
rl_map_rc_images() {
  local file="${1:-}" remote="${2:-}" registry="${3:-}" pins pin name rc final work failed=0
  pins="$(rl_rc_image_pins "$file")" || return 1
  [ -n "$pins" ] || return 0
  local mapped=()
  while read -r name rc; do
    if final="$(rl_rc_pin_final "$remote" "$registry" "$name" "$rc")"; then
      mapped+=("${name} ${rc} ${final}")
    else
      failed=1
    fi
  done <<<"$pins"
  [ "$failed" -eq 0 ] || return 1
  work="$(mktemp)"
  cp "$file" "$work"
  for pin in "${mapped[@]}"; do
    read -r name rc final <<<"$pin"
    sed -E "s#${RL_IMAGE_BEFORE}${name//./\\.}:${rc//./\\.}${RL_IMAGE_AFTER}#\\1${name}:${final}\\2#g" "$work" > "$work.next"
    mv "$work.next" "$work"
  done
  cat "$work" > "$file"
  rm -f "$work"
  printf '%s\n' "${mapped[@]}"
}

# rl_stamp_images_like FILE REFERENCE: stamps every NAME:0.0.0 image in FILE with the
# tag REFERENCE (another values file, such as the one a tested release candidate was
# packaged with) gives the same image, so a promoted chart pins exactly the images its
# candidate ran. Prints "NAME TAG" per image; an image REFERENCE lacks fails.
rl_stamp_images_like() {
  if [ ! -f "${2:-}" ]; then
    echo "ERROR: no reference file [${2:-}]" >&2
    return 1
  fi
  rl_stamp_images_with "$1" rl_image_tag "$2"
}

# rl_latest_version PREFIX COMMIT KIND: the version (PREFIX removed) of the highest
# <prefix>X.Y.Z-rc.N tag (KIND rc) or <prefix>X.Y.Z tag (KIND final) reachable from
# COMMIT in this repository. Fails when COMMIT is not a commit, KIND is neither, or no
# such tag exists.
rl_latest_version() {
  local prefix="${1:-}" commit="${2:-}" kind="${3:-}" tag
  if [ -z "$prefix" ] || ! git rev-parse -q --verify "${commit}^{commit}" >/dev/null; then
    echo "ERROR: a tag prefix and a commit are required, got [${prefix}] [${commit}]" >&2
    return 1
  fi
  case "$kind" in
    rc) tag="$(rl_latest_rc "$prefix" "$commit")" ;;
    final) tag="$(rl_latest_final "$prefix" "$commit")" ;;
    *) echo "ERROR: the kind of version is rc or final, not [${kind}]" >&2; return 1 ;;
  esac
  if [ -z "$tag" ]; then
    echo "ERROR: no ${kind} ${prefix}X.Y.Z tag reachable from ${commit}" >&2
    return 1
  fi
  printf '%s\n' "${tag#"$prefix"}"
}

_rl_local_version_of() {
  rl_latest_version "${3}-v" "$1" "$2"
}

# rl_stamp_local_images FILE COMMIT KIND: stamps every NAME:0.0.0 image in FILE with the
# version of the latest NAME-vX.Y.Z-rc.N (KIND rc) or NAME-vX.Y.Z (KIND final) tag of
# this repository reachable from COMMIT, for a chart that pins images the same
# repository builds: a release candidate chart takes the candidates the homelab runs,
# and a reference to the public registry, which holds finals only, takes a final.
# Prints "NAME VERSION" per image; a file without placeholders is left alone.
rl_stamp_local_images() {
  rl_stamp_images_with "$1" _rl_local_version_of "$2" "$3"
}

# rl_resolve_point REF: the commit a promotion starts from. "latest" (or empty) is
# the tip of origin/main; otherwise REF must be a release-candidate tag on main.
rl_resolve_point() {
  local ref="${1:-latest}" commit
  if [ "$ref" = "latest" ]; then
    git rev-parse origin/main
    return
  fi
  if ! [[ "$ref" =~ -rc\.[0-9]+$ ]] || ! rl_tag_exists "$ref"; then
    echo "ERROR: ${ref} is not a release-candidate tag in this repository" >&2
    return 1
  fi
  commit=$(git rev-list -n 1 "$ref")
  if ! git merge-base --is-ancestor "$commit" origin/main; then
    echo "ERROR: ${ref} is not on main" >&2
    return 1
  fi
  printf '%s\n' "$commit"
}

# rl_highlights FILE FINAL: the hand-written highlights a release leads with, from the
# optional FILE (the repository's .github/release-highlights.md, written during the
# release wave). Format: the first line is `<!-- release: X.Y.Z -->`, the exact version
# being published (FINAL without its tag prefix, so a patch release never repeats the
# highlights of the one before), then an intro line, then groups under the headings
# `### Breaking changes`, `### New`, `### Fixed` and `### Faster`. Prints the text
# without the marker line. Prints nothing when FILE is unset, absent or blank. Fails
# with an ERROR when a non-blank file lacks the marker on its first line, has a
# malformed marker, names another version, or has a heading that is not one of the four,
# so the dry run shows it.
rl_highlights() {
  local file="${1:-}" final="${2:-}" version marker text bad
  { [ -n "$file" ] && [ -f "$file" ]; } || return 0
  text="$(cat "$file")"
  [ -n "${text//[[:space:]]/}" ] || return 0
  version="${final##*[!0-9.]}"
  marker="$(head -n 1 "$file" | sed -nE 's/^<!-- release: ([0-9]+\.[0-9]+\.[0-9]+) -->$/\1/p')"
  if [ -z "$marker" ]; then
    echo "ERROR: ${file} must open with <!-- release: ${version} --> on its first line" >&2
    return 1
  fi
  if [ "$marker" != "$version" ]; then
    echo "ERROR: ${file} is for release ${marker}, not ${version}; write the highlights of this release" >&2
    return 1
  fi
  bad="$(tail -n +2 "$file" | grep -E '^#{1,6} ' | grep -vxE '### (Breaking changes|New|Fixed|Faster)' || true)"
  if [ -n "$bad" ]; then
    echo "ERROR: ${file} has headings other than Breaking changes, New, Fixed and Faster (###): ${bad}" >&2
    return 1
  fi
  tail -n +2 "$file" | sed '/./,$!d'
}

# rl_notes_document PREV SRC FINAL [PATH]: the release body: the highlights file named by
# RL_HIGHLIGHTS_FILE when it exists (see rl_highlights), then the user-facing notes since
# PREV (limited to PATH when given), a single line when there are none, and a link to
# every commit when the repository is known (GITHUB_SERVER_URL and GITHUB_REPOSITORY, set
# in Actions).
rl_notes_document() {
  local prev="$1" src="$2" final="$3" notes highlights
  highlights="$(rl_highlights "${RL_HIGHLIGHTS_FILE:-}" "$final")" || return 1
  notes="$(rl_release_notes "$prev" "$src" "${4:-}")"
  [ -z "$highlights" ] || printf '%s\n\n' "$highlights"
  echo "## Changes${prev:+ since ${prev}}"
  echo
  if [ -n "$notes" ]; then printf '%s\n\n' "$notes"; else printf 'No user-facing changes: maintenance only.\n\n'; fi
  if [ -n "$prev" ] && [ -n "${GITHUB_REPOSITORY:-}" ]; then
    echo "All commits: ${GITHUB_SERVER_URL:-https://github.com}/${GITHUB_REPOSITORY}/compare/${prev}...${final}"
  fi
}

# rl_release_notes FROM TO [PATH]: Markdown notes for the people who use the release,
# from the conventional commits in FROM..TO (FROM empty: all history up to TO), limited to
# commits touching PATH when given. The rule:
#   always kept: breaking changes, whoever wrote them: a `!` after the type, or a
#             `BREAKING CHANGE:` / `BREAKING-CHANGE:` footer; even a bot's or [skip ci];
#   kept:     feat (New), fix (Fixed), perf (Faster), each as its description without the
#             type prefix, plus docs when RL_NOTES_DOCS=true (a repository whose product is
#             its documentation);
#   left out: every other type (test, ci, build, chore, style, refactor, revert); any type
#             scoped test, tests, ci, build, deps, deps-dev, lint, sonar, sonarqube,
#             tooling, chore, staging or quality (a deps commit about security, a CVE, a
#             vulnerability or a GHSA stays); a feat, fix or perf that says "address(es)
#             review findings/comments/feedback" or "satisfy the lint/linter/sonar/
#             sonarqube/codeql"; [skip ci] commits; commits a bot authored (an author name
#             ending in [bot]); subjects that are not conventional.
#   exception: a commit with the trailer `Release-Notes: keep` is always kept, in the
#             section of its type (New for feat, Faster for perf, Fixed for the rest).
# Prints nothing when no commit in the range affects users.
rl_release_notes() {
  local from="$1" to="$2" range paths=() breaking
  range="$to"
  [ -n "$from" ] && range="${from}..${to}"
  [ -n "${3:-}" ] && paths=(-- "$3")
  breaking="$(git log --no-merges --extended-regexp --grep='^BREAKING[ -]CHANGE:' --format='%h' "$range" "${paths[@]}")"
  git log --no-merges --format='%h%x09%s%x09%an%x09%(trailers:key=Release-Notes,valueonly,unfold,separator=%x2C)' "$range" "${paths[@]}" \
    | awk -F '\t' -v docs="${RL_NOTES_DOCS:-false}" -v breaking="$breaking" '
        BEGIN {
          n = split(breaking, hashes, "\n")
          for (i = 1; i <= n; i++) if (hashes[i] != "") footer[hashes[i]] = 1
        }
        function add(section, desc) {
          desc = toupper(substr(desc, 1, 1)) substr(desc, 2)
          body[section] = body[section] "- " desc " (" $1 ")\n"
        }
        function internal(scope, desc) {
          if (scope ~ /^(test|tests|ci|build|deps|deps-dev|lint|sonar|sonarqube|tooling|chore|staging|quality)$/) {
            return !(scope ~ /^deps/ && tolower(desc) ~ /security|cve|vulnerab|ghsa/)
          }
          desc = tolower(desc)
          return desc ~ /address(es|ed)? review (findings|comments|feedback)/ || desc ~ /satisfy (the )?(lint|linter|sonar|sonarqube|codeql)/
        }
        function section_of(type, keep) {
          if (type == "feat") return "feat"
          if (type == "perf") return "perf"
          if (type == "fix" || keep) return "fix"
          if (type == "docs" && docs == "true") return "docs"
          return ""
        }
        {
          if (!match($2, /^[a-z]+(\([^)]*\))?!?: /)) next
          head = substr($2, 1, RLENGTH - 2); desc = substr($2, RLENGTH + 1)
          if (head ~ /!$/ || ($1 in footer)) { add("breaking", desc); next }
          if ($3 ~ /\[bot\]$/ || index($2, "[skip ci]") > 0) next
          type = head; sub(/[(!].*/, "", type)
          scope = ""
          if (match(head, /\([^)]*\)/)) scope = substr(head, RSTART + 1, RLENGTH - 2)
          keep = ($4 == "keep")
          if (!keep && internal(scope, desc)) next
          section = section_of(type, keep)
          if (section != "") add(section, desc)
        }
        END {
          split("breaking feat fix perf docs", order, " ")
          title["breaking"] = "Breaking changes"; title["feat"] = "New"
          title["fix"] = "Fixed"; title["perf"] = "Faster"; title["docs"] = "Documentation"
          for (i = 1; i <= 5; i++) {
            s = order[i]
            if (body[s] != "") printf "### %s\n\n%s\n", title[s], body[s]
          }
        }'
}

# Promotion bookkeeping. DRY_RUN="true" (the default) records what would happen and
# changes nothing: no tag, no push.
RL_NEW_TAGS=()
RL_NEW_TAG_SOURCES=()
RL_WORKTREES=()

rl_is_dry() {
  [ "${DRY_RUN:-true}" = "true" ]
}

# rl_make_tag FINAL_TAG FROM_TAG: plan an annotated final tag on FROM_TAG's commit.
# Nothing is created until rl_push_new_tags, so a run that stops early leaves no tag.
rl_make_tag() {
  RL_NEW_TAGS+=("$1")
  RL_NEW_TAG_SOURCES+=("$2")
}

# rl_push_new_tags: create every planned tag and push them all or none. A rejected
# push deletes the local tags again, so a re-run starts from the same state.
rl_push_new_tags() {
  local i
  echo "Final tags: ${RL_NEW_TAGS[*]:-none}"
  rl_is_dry && return 0
  [ "${#RL_NEW_TAGS[@]}" -gt 0 ] || return 0
  for i in "${!RL_NEW_TAGS[@]}"; do
    git tag -a "${RL_NEW_TAGS[$i]}" -m "Release ${RL_NEW_TAGS[$i]} (promoted from ${RL_NEW_TAG_SOURCES[$i]})" \
      "$(git rev-list -n 1 "${RL_NEW_TAG_SOURCES[$i]}")"
  done
  if ! git push --atomic origin "${RL_NEW_TAGS[@]/#/refs/tags/}"; then
    git tag -d "${RL_NEW_TAGS[@]}" >/dev/null
    echo "ERROR: pushing the final tags failed; none was created" >&2
    return 1
  fi
}

# rl_checkout_at COMMIT: a scratch worktree of COMMIT, its path in RL_CHECKOUT (call it
# directly, not in $(...), so rl_remove_worktrees can find it).
rl_checkout_at() {
  RL_CHECKOUT="$(mktemp -d)/src"
  git worktree add --quiet --detach "$RL_CHECKOUT" "$1"
  RL_WORKTREES+=("$RL_CHECKOUT")
}

rl_remove_worktrees() {
  local wt
  for wt in "${RL_WORKTREES[@]}"; do git worktree remove --force "$wt" 2>/dev/null || true; done
  return 0
}

# rl_add_release OUT_DIR TAG TITLE NOTES_FILE: one line of OUT_DIR/releases.tsv, which
# the workflow's release job turns into GitHub Releases (NOTES_FILE is relative to OUT_DIR).
rl_add_release() {
  printf '%s\t%s\t%s\n' "$2" "$3" "$4" >> "$1/releases.tsv"
}

# rl_promote_single PREFIX TITLE OUT_DIR: promote a release candidate of a repository
# with one version stream (kmctl, kubemoot-docs). RC_TAG names it: a <prefix>X.Y.Z-rc.N
# tag on main is promoted as named; "latest" (or another prefix's tag) takes the highest
# candidate reachable from that point. Plans the final <prefix>X.Y.Z tag on the
# candidate's commit, writes OUT_DIR/notes.md and OUT_DIR/releases.tsv, pushes the tag
# unless DRY_RUN, and prints final_tag=, previous_tag=, commit=, and rc_tag= lines for
# $GITHUB_OUTPUT (everything else goes to stderr).
rl_promote_single() {
  local prefix="$1" title="$2" out="$3" point rc_tag final src prev
  point=$(rl_resolve_point "${RC_TAG:-latest}") || return 1
  # A commit can carry several candidates (a forced rebuild): a named candidate of this
  # prefix is promoted as named; "latest" takes the highest one.
  if [[ "${RC_TAG:-}" == "${prefix}"* ]] && rl_is_rc "${RC_TAG#"$prefix"}"; then
    rc_tag="$RC_TAG"
  else
    rc_tag=$(rl_latest_rc "$prefix" "$point")
  fi
  if [ -z "$rc_tag" ]; then
    echo "ERROR: no ${prefix}X.Y.Z-rc.N tag at or before ${RC_TAG:-latest}" >&2
    return 1
  fi
  final="${prefix}$(rl_final_of "${rc_tag#"$prefix"}")"
  if rl_tag_exists "$final"; then
    echo "ERROR: ${final} is already released" >&2
    return 1
  fi
  src=$(git rev-list -n 1 "$rc_tag")
  prev=$(rl_latest_final "$prefix" "$src")
  echo "Promoting ${rc_tag} (commit ${src}) to ${final}; dry run: ${DRY_RUN:-true}" >&2
  mkdir -p "$out"
  rl_notes_document "$prev" "$src" "$final" > "${out}/notes.md"
  : > "${out}/releases.tsv"
  rl_add_release "$out" "$final" "${title} ${final#"$prefix"}" notes.md
  rl_make_tag "$final" "$rc_tag"
  rl_push_new_tags >&2
  printf 'final_tag=%s\nprevious_tag=%s\ncommit=%s\nrc_tag=%s\n' "$final" "$prev" "$src" "$rc_tag"
}

# Release signing. Keyless: cosign signs each image or chart by digest in the release
# registry with the GitHub OIDC identity of the running workflow, so no key is stored
# anywhere; the signature is stored in the registry next to the artifact. An artifact
# that already carries a signature from this workflow is not signed again. Signed
# references are recorded in OUT_DIR/subjects.tsv (repository, digest), from which the
# workflow's attest job records SLSA build provenance. A dry run signs nothing and
# records nothing, but checks that cosign runs and prints the identity the signatures
# would carry.
#
# Verify a signature:
#   cosign verify <repository>@<digest> \
#     --certificate-identity https://github.com/<owner>/<repo>/.github/workflows/publish-release.yaml@refs/heads/main \
#     --certificate-oidc-issuer https://token.actions.githubusercontent.com
#
# Env: DRY_RUN, RELEASE_REGISTRY, GHCR_USERNAME and GHCR_TOKEN (cosign logs in to the
# release registry with them on a real run), and the GitHub Actions variables
# ACTIONS_ID_TOKEN_REQUEST_URL and ACTIONS_ID_TOKEN_REQUEST_TOKEN (present when the job
# has id-token: write), GITHUB_SERVER_URL, and GITHUB_WORKFLOW_REF.
RL_SIGN_ISSUER="https://token.actions.githubusercontent.com"
RL_SIGN_IDENTITY=""
RL_SIGN_SUBJECTS=""

# rl_sign_preflight OUT_DIR: before anything is published, cosign must run and, for a
# real run or any run in GitHub Actions, the job must be able to mint the OIDC token
# cosign signs with. A real run logs cosign in to the release registry.
rl_sign_preflight() {
  local version
  RL_SIGN_SUBJECTS="$1/subjects.tsv"
  : > "$RL_SIGN_SUBJECTS"
  version=$(cosign version 2>/dev/null | sed -nE 's/^GitVersion:[[:space:]]+//p' || true)
  if [ -z "$version" ]; then
    echo "ERROR: cosign is required to sign the release and does not run" >&2
    return 1
  fi
  _rl_sign_require_oidc || return 1
  [ -z "${GITHUB_WORKFLOW_REF:-}" ] || RL_SIGN_IDENTITY="${GITHUB_SERVER_URL:-https://github.com}/${GITHUB_WORKFLOW_REF}"
  echo "signing: cosign ${version}, identity ${RL_SIGN_IDENTITY:-<workflow>@<ref>}, issuer ${RL_SIGN_ISSUER}"
  rl_is_dry && return 0
  _rl_sign_login
}

# _rl_sign_require_oidc: a real run, and any run in GitHub Actions, needs the OIDC token
# request variables a job with id-token: write has.
_rl_sign_require_oidc() {
  if { [ -z "${ACTIONS_ID_TOKEN_REQUEST_URL:-}" ] || [ -z "${ACTIONS_ID_TOKEN_REQUEST_TOKEN:-}" ]; } \
     && { ! rl_is_dry || [ "${GITHUB_ACTIONS:-}" = "true" ]; }; then
    echo "ERROR: no GitHub OIDC token for keyless signing: the job needs permissions id-token: write" >&2
    return 1
  fi
}

# _rl_sign_login: log cosign in to the release registry host, where the signatures go.
_rl_sign_login() {
  if [ -z "${GHCR_TOKEN:-}" ] || [ -z "${GHCR_USERNAME:-}" ]; then
    echo "ERROR: GHCR_USERNAME and GHCR_TOKEN are required to store the signatures" >&2
    return 1
  fi
  if ! echo "${GHCR_TOKEN}" | cosign login "${RELEASE_REGISTRY%%/*}" -u "${GHCR_USERNAME}" --password-stdin; then
    echo "ERROR: cosign cannot log in to ${RELEASE_REGISTRY%%/*}" >&2
    return 1
  fi
}

# rl_signed REF: true when REF already carries a signature from this workflow.
rl_signed() {
  [ -n "$RL_SIGN_IDENTITY" ] && cosign verify "$1" --certificate-identity "$RL_SIGN_IDENTITY" \
    --certificate-oidc-issuer "$RL_SIGN_ISSUER" >/dev/null 2>&1
}

# rl_sign_artifact REPOSITORY DIGEST [earlier]: sign REPOSITORY@DIGEST in the release
# registry and record it for the provenance attestation. The signing is recursive: a
# multi-arch index and every platform manifest it lists each carry a keyless signature
# (a policy controller or a node verifies the child digest it resolves); an image or chart
# that is no index is signed alone. An artifact already signed by this workflow is not
# signed again; it is still recorded unless "earlier" says an earlier release published
# it (and attested it then). A failure returns non-zero, which stops the release before
# any tag is pushed. The children of an index are recorded with rl_sign_record.
rl_sign_artifact() {
  local repo="$1" digest="$2" earlier="${3:-}"
  if rl_is_dry; then
    echo "sign ${repo}@${digest} (dry run: not signed)"
    return 0
  fi
  if ! [[ "$digest" =~ ^sha256:[0-9a-f]{64}$ ]]; then
    echo "ERROR: refusing to sign ${repo} without a sha256 digest (got [${digest}])" >&2
    return 1
  fi
  if rl_signed "${repo}@${digest}"; then
    echo "already signed ${repo}@${digest}"
    [ -z "$earlier" ] || return 0
  else
    if ! cosign sign --yes --recursive "${repo}@${digest}"; then
      echo "ERROR: signing ${repo}@${digest} failed" >&2
      return 1
    fi
    echo "signed ${repo}@${digest}"
  fi
  rl_sign_record "$repo" "$digest"
}

# rl_sign_record REPOSITORY DIGEST: record REPOSITORY@DIGEST for the provenance attestation,
# one attestation per recorded line. A multi-arch image records its index and each child
# platform manifest, which rl_sign_artifact's recursive signing has already signed.
rl_sign_record() {
  printf '%s\t%s\n' "$1" "$2" >> "$RL_SIGN_SUBJECTS"
}

# rl_index_children: reads a manifest (JSON) on stdin and prints the digest of each platform
# manifest it lists, one per line; an image manifest lists none. Fails on input that is not
# JSON, so an unreadable manifest is never read as "no children".
rl_index_children() {
  jq -r '(.manifests // []) | .[] | .digest | select(test("^sha256:[0-9a-f]{64}$"))' 
}

# rl_chart_repo TGZ: the release registry repository of a packaged chart.
rl_chart_repo() {
  echo "${RELEASE_REGISTRY}/charts/$(helm show chart "$1" | sed -n 's/^name: //p')"
}

# rl_sign_subjects_json: the recorded references as a JSON array of {name, digest}, the
# matrix of the workflow's attest job.
rl_sign_subjects_json() {
  awk -F'\t' 'BEGIN { printf "[" } NR > 1 { printf "," } { printf "{\"name\":\"%s\",\"digest\":\"%s\"}", $1, $2 } END { print "]" }' \
    "$RL_SIGN_SUBJECTS"
}
