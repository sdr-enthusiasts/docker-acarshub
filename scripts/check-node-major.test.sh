#!/usr/bin/env bash
# Tests for check-node-major.sh. Each case builds a throwaway repo layout and
# asserts the checker's exit status.

set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
checker="${here}/check-node-major.sh"
tmp="$(mktemp -d)"
trap 'rm -rf "${tmp}"' EXIT

passed=0
failed=0

# make_repo <dir> <docker-major> <flake-attr> <engines-range> <workflow-major>
make_repo() {
  local dir="$1"
  mkdir -p "${dir}/.github/workflows"
  printf 'FROM node:%s.1.0-slim AS builder\nFROM debian:stable\n' "$2" >"${dir}/Dockerfile"
  printf '{\n  packages = [\n    pkgs.%s # node\n  ];\n}\n' "$3" >"${dir}/flake.nix"
  printf '{\n  "engines": {\n    "node": "%s",\n    "npm": ">=11"\n  }\n}\n' "$4" >"${dir}/package.json"
  printf 'steps:\n  - uses: actions/setup-node@v6\n    with:\n      node-version: "%s"\n' "$5" >"${dir}/.github/workflows/ci.yml"
}

# expect <name> <expected-status> <dir>
expect() {
  local status=0
  "${checker}" "$3" >/dev/null 2>&1 || status=$?
  if [[ "${status}" -eq "$2" ]]; then
    passed=$((passed + 1))
  else
    echo "FAIL: $1 (expected exit $2, got ${status})" >&2
    failed=$((failed + 1))
  fi
}

make_repo "${tmp}/aligned" 26 nodejs_26 ">=26" 26
expect "all locations on the same major pass" 0 "${tmp}/aligned"

make_repo "${tmp}/docker-ahead" 28 nodejs_26 ">=26" 26
expect "Dockerfile bumped without the flake fails" 1 "${tmp}/docker-ahead"

make_repo "${tmp}/engines-behind" 26 nodejs_26 ">=24.0.0" 26
expect "engines floor on an older major fails" 1 "${tmp}/engines-behind"

make_repo "${tmp}/workflow-ahead" 26 nodejs_26 ">=26" 28
expect "setup-node on a different major fails" 1 "${tmp}/workflow-ahead"

make_repo "${tmp}/flake-ahead" 26 nodejs_28 ">=26" 26
expect "flake on a different major fails" 1 "${tmp}/flake-ahead"

make_repo "${tmp}/unversioned" 26 nodejs ">=26" 26
expect "unversioned nodejs in flake fails" 1 "${tmp}/unversioned"

mkdir -p "${tmp}/empty"
expect "no declarations at all fails" 1 "${tmp}/empty"

echo "check-node-major tests: ${passed} passed, ${failed} failed"
[[ "${failed}" -eq 0 ]]
