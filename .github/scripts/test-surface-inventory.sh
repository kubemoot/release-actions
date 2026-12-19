#!/usr/bin/env bash
# Tests surface-inventory.sh: the committed inventory matches the code, and the generator reads
# inputs and outputs of an action.
# Usage: bash .github/scripts/test-surface-inventory.sh   (exit 0 = all passed)
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
script="${here}/surface-inventory.sh"
inventory="${here}/../surface-inventory.txt"
fail=0

check() {
  local name="$1" want="$2" got="$3"
  if [ "$want" = "$got" ]; then echo "ok   ${name}"; else echo "FAIL ${name} (want '${want}', got '${got}')"; fail=1; fi
}

scratch="$(mktemp -d)"
trap 'rm -rf "${scratch}"' EXIT
mkdir -p "${scratch}/one" "${scratch}/two"
printf 'inputs:\n  b:\n    default: x\n  a:\n    default: y\noutputs:\n  out:\n    value: z\n' > "${scratch}/one/action.yml"
printf 'runs:\n  using: composite\n' > "${scratch}/two/action.yaml"
check "inputs and outputs are listed, sorted, an action without any adds nothing" \
  "one/inputs/a|one/inputs/b|one/outputs/out" "$(bash "$script" "${scratch}" | paste -sd'|')"
check "the committed inventory matches the actions" "$(cat "${inventory}")" "$(bash "$script" "${here}/../..")"
check "the no-silent-removal inputs are in the inventory" "3" "$(grep -c '^no-silent-removal/inputs/' "${inventory}")"

exit "$fail"
