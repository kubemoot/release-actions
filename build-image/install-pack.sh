#!/usr/bin/env bash
# Install pack, the Cloud Native Buildpacks CLI, on a GitHub-hosted arm64 runner from a
# pinned release, after checking the tarball's sha256 against the one recorded here (the
# digest GitHub reports for the release asset, confirmed by hashing the download). A
# tarball that does not match is never unpacked.
# Usage: install-pack.sh [DEST_DIR]   (default /usr/local/bin; sudo is used when it is not writable)
# Env (the tests): PACK_URL replaces the download URL; PACK_SHA256 replaces the pinned sum.
# Tested by tests/test-install-pack.sh.
set -euo pipefail

PACK_VERSION="v0.41.0"
PACK_SHA256="${PACK_SHA256:-a8748679a55805b80571da062e4743aec09b4ddcc91239be39298a8062d25fe4}"
PACK_URL="${PACK_URL:-https://github.com/buildpacks/pack/releases/download/${PACK_VERSION}/pack-${PACK_VERSION}-linux-arm64.tgz}"
dest="${1:-/usr/local/bin}"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
curl -fsSL -o "${work}/pack.tgz" "$PACK_URL"
got="$(sha256sum "${work}/pack.tgz" | cut -d' ' -f1)"
if [ "$got" != "$PACK_SHA256" ]; then
  echo "ERROR: pack tarball sha256 ${got} does not match the pinned ${PACK_SHA256}" >&2
  exit 1
fi
tar -xzf "${work}/pack.tgz" -C "$work" pack
if [ -w "$dest" ]; then install -m 0755 "${work}/pack" "${dest}/pack"; else sudo install -m 0755 "${work}/pack" "${dest}/pack"; fi
echo "installed pack ${PACK_VERSION} to ${dest}"
