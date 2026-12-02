#!/usr/bin/env bash
# Fails if the Node.js major version differs between the places that declare
# it. Renovate bumps the Dockerfile, package.json engines and setup-node
# workflows, but nothing bumps the `nodejs_NN` attribute in flake.nix, so a
# new Node major would otherwise land with the dev shell silently left behind.
#
# Usage: check-node-major.sh [repo-root]

set -euo pipefail

root="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"

declare -a sources=()
declare -a majors=()
errors=0

record() {
  sources+=("$1")
  majors+=("$2")
}

fail() {
  echo "check-node-major: $1" >&2
  errors=$((errors + 1))
}

# Dockerfile: every `FROM node:<version>` stage.
dockerfile="${root}/Dockerfile"
if [[ -f "${dockerfile}" ]]; then
  while IFS=: read -r line major; do
    record "Dockerfile:${line} (FROM node:)" "${major}"
  done < <(grep -nE '^FROM[[:space:]]+node:[0-9]+' "${dockerfile}" |
    sed -E 's/^([0-9]+):FROM[[:space:]]+node:([0-9]+).*/\1:\2/')
fi

# flake.nix: every `nodejs_NN`. A bare `nodejs` follows whatever nixpkgs
# currently considers the default line, which is how the dev shell drifted
# in the first place, so it is rejected outright.
flake="${root}/flake.nix"
if [[ -f "${flake}" ]]; then
  while IFS=: read -r line major; do
    record "flake.nix:${line} (nodejs_NN)" "${major}"
  done < <(sed -E 's/#.*$//' "${flake}" | grep -noE 'nodejs_[0-9]+' |
    sed -E 's/^([0-9]+):nodejs_([0-9]+)$/\1:\2/')

  while IFS= read -r line; do
    fail "flake.nix:${line} uses unversioned 'nodejs'; use 'nodejs_NN' so the major is explicit"
  done < <(sed -E 's/#.*$//' "${flake}" |
    grep -nE '(^|[^A-Za-z0-9_-])nodejs([^A-Za-z0-9_-]|$)' | cut -d: -f1)
fi

# package.json engines.node: the first integer in the range is the floor.
pkg="${root}/package.json"
if [[ -f "${pkg}" ]]; then
  engines_node="$(sed -nE 's/^[[:space:]]*"node":[[:space:]]*"([^"]*)".*/\1/p' "${pkg}" | head -n 1)"
  if [[ -z "${engines_node}" ]]; then
    fail "package.json has no engines.node"
  else
    major="$(grep -oE '[0-9]+' <<<"${engines_node}" | head -n 1)"
    record "package.json (engines.node \"${engines_node}\")" "${major}"
  fi
fi

# GitHub workflows: actions/setup-node `node-version`.
workflows="${root}/.github/workflows"
if [[ -d "${workflows}" ]]; then
  while IFS=: read -r file line major; do
    record "${file#"${root}/"}:${line} (node-version)" "${major}"
  done < <(grep -rnHE '^[[:space:]]*node-version:[[:space:]]*["'\'']?[0-9]+' \
    --include='*.yml' --include='*.yaml' "${workflows}" |
    sed -E 's/^([^:]+):([0-9]+):[[:space:]]*node-version:[[:space:]]*["'\'']?([0-9]+).*/\1:\2:\3/')
fi

if [[ ${#majors[@]} -eq 0 ]]; then
  fail "no Node.js version declarations found under ${root}"
fi

expected="${majors[0]:-}"
mismatch=0
for m in "${majors[@]}"; do
  if [[ "${m}" != "${expected}" ]]; then
    mismatch=1
  fi
done

if [[ ${mismatch} -eq 1 ]]; then
  fail "Node.js major versions disagree:"
  for i in "${!sources[@]}"; do
    echo "  ${majors[$i]}  ${sources[$i]}" >&2
  done
  echo "Bump every location above to the same major (flake.nix needs nixpkgs to ship nodejs_NN first)." >&2
fi

if [[ ${errors} -gt 0 ]]; then
  exit 1
fi

echo "check-node-major: Node.js ${expected} everywhere (${#majors[@]} declarations)"
