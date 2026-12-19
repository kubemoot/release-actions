#!/usr/bin/env bash
# Prints this repository's public surface: every input and output of every composite action, one
# `<action>/<kind>/<name>` line each, sorted. Committed as .github/surface-inventory.txt and guarded
# by the no-silent-removal action on pull requests: a removed line needs a feat! commit or a Removes: line.
# Usage: bash .github/scripts/surface-inventory.sh [ROOT]
set -euo pipefail

root="${1:-.}"
cd "${root}"
for file in */action.y*ml; do
  dir="${file%/*}"
  for kind in inputs outputs; do
    kind="${kind}" yq -r '.[strenv(kind)] // {} | keys | .[]' "${file}" | sed "s|^|${dir}/${kind}/|"
  done
done | LC_ALL=C sort
