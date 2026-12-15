#!/usr/bin/env bash
# Tests for build-image/install-pack.sh against a local tarball (file:// URL).
# Usage: bash tests/test-install-pack.sh   (exit 0 = all passed)
set -euo pipefail

here="$(cd "$(dirname "$0")/../build-image" && pwd)"
failures=0
check() {
  if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: want [$2] got [$3]"; failures=$((failures + 1)); fi
}
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p "${work}/src" "${work}/dest"
printf '#!/bin/sh\necho fake pack\n' > "${work}/src/pack"
chmod +x "${work}/src/pack"
tar -czf "${work}/pack.tgz" -C "${work}/src" pack
sum="$(sha256sum "${work}/pack.tgz" | cut -d' ' -f1)"
run() { PACK_URL="file://${work}/pack.tgz" PACK_SHA256="$1" bash "${here}/install-pack.sh" "${work}/dest" >/dev/null 2>&1 && echo 0 || echo 1; }

check "a tarball with the pinned sum installs" "0" "$(run "$sum")"
check "the installed binary is executable" "fake pack" "$("${work}/dest/pack")"
rm -f "${work}/dest/pack"
check "a tarball with another sum is refused" "1" "$(run "0000000000000000000000000000000000000000000000000000000000000000")"
check "a refused tarball installs nothing" "no" "$([ -e "${work}/dest/pack" ] && echo yes || echo no)"
check "a download that fails is refused" "1" "$(PACK_URL="file://${work}/missing.tgz" PACK_SHA256="$sum" bash "${here}/install-pack.sh" "${work}/dest" >/dev/null 2>&1 && echo 0 || echo 1)"
check "the pinned sum is a sha256" "64" "$(sed -n 's/^PACK_SHA256=.*:-\([0-9a-f]*\)}"/\1/p' "${here}/install-pack.sh" | tr -d '\n' | wc -c | tr -d ' ')"
check "the pinned download is the arm64 build" 1 "$(grep -c 'linux-arm64.tgz' "${here}/install-pack.sh")"

[ "$failures" -eq 0 ] || { echo "${failures} failed"; exit 1; }
echo "all install-pack tests passed"
