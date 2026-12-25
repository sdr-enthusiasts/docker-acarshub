# Multiarch / arm64 build support
# Register QEMU binfmt_misc handlers + create a docker-container buildx builder.
# Must be re-run after every reboot (binfmt_misc is volatile kernel state).

# Run persist-binfmt once to survive reboots without re-running this.
setup-multiarch:
    @echo "Registering QEMU user-space emulators via Docker binfmt image..."
    docker run --privileged --rm tonistiigi/binfmt --install arm64
    @echo "Creating multiarch buildx builder (docker-container driver)..."
    docker buildx create --use --driver docker-container --name multiarch --bootstrap 2>/dev/null \
      || docker buildx use multiarch
    docker buildx inspect multiarch
    @echo "✅ Multiarch ready. Build arm64 with: just build-arm64"

# Make the QEMU binfmt registration survive reboots by writing an entry to
# /etc/binfmt.d/ and restarting systemd-binfmt.  Requires sudo.

# Must run just setup-multiarch first (it installs /usr/bin/qemu-aarch64-static).
persist-binfmt:
    #!/usr/bin/env bash
    set -euo pipefail
    if [ ! -f /usr/bin/qemu-aarch64-static ]; then
        echo "❌ /usr/bin/qemu-aarch64-static not found — run 'just setup-multiarch' first"
        exit 1
    fi
    sudo tee /etc/binfmt.d/qemu-aarch64.conf > /dev/null <<'BINFMT'
    :qemu-aarch64:M:0:\x7fELF\x02\x01\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x02\x00\xb7\x00:\xff\xff\xff\xff\xff\xff\xff\x00\xff\xff\xff\xff\xff\xff\xff\xff\xfe\xff\xff\xff:/usr/bin/qemu-aarch64-static:F
    BINFMT
        sudo systemctl restart systemd-binfmt.service
        echo "✅ arm64 binfmt persisted to /etc/binfmt.d/qemu-aarch64.conf (survives reboots)"

    # Build the Docker image for linux/arm64 and load it into the local daemon.
    # Requires arm64 binfmt to be registered (just setup-multiarch).

build-arm64:
    docker buildx build --platform linux/arm64 --load -t ah:arm64-test .

# Development servers
web:
    ./dev-watch.sh

server:
    cd acarshub-backend && env $(grep -v '^#' ../.env | xargs) npm run dev

# Node.js dependency updates
update:
    npm-chck -uE -i @acarshub/types || true

bump:
    npm i

# Testing commands
test:
    cd acarshub-react && npm test

test-watch:
    cd acarshub-react && npm run test:watch

test-ui:
    cd acarshub-react && npm run test:ui

test-coverage:
    cd acarshub-react && npm run test:coverage

# Backend Testing commands
test-backend:
    cd acarshub-backend && npm test

test-backend-watch:
    cd acarshub-backend && npm run test:watch

test-backend-coverage:
    cd acarshub-backend && npm run test:coverage

# Performance Testing commands
# Run Lighthouse CI (performance + accessibility audits) in Docker.
#
# Lighthouse needs a real Chrome, which the Nix dev shell deliberately does
# not provide: pkgs.chromium is a 1.7 GiB closure and would land in the
# critical path of every `nix develop` and every lint.yaml run. The
# Playwright base image already ships Chromium, so this mirrors the
# `test-e2e-docker` pattern. See Dockerfile.lighthouse.
#
# HTML and JSON reports are written to ./lighthouse-reports on the host.
# The container runs as root, so those files are root-owned.
lighthouse:
    @echo "Building Lighthouse image (Dockerfile.lighthouse)..."
    docker build -f Dockerfile.lighthouse -t ah:lighthouse .
    @echo "Running Lighthouse CI (6 pages x 3 runs)..."
    mkdir -p lighthouse-reports
    docker run --rm \
        -v "{{ justfile_directory() }}/lighthouse-reports:/work/acarshub-react/.lighthouseci/reports" \
        ah:lighthouse
    @echo "✅ Lighthouse assertions passed — reports in ./lighthouse-reports/"

# Collect only, skipping assertions — useful for seeing raw scores when
# re-baselining the thresholds in acarshub-react/lighthouserc.json.
lighthouse-collect:
    docker build -f Dockerfile.lighthouse -t ah:lighthouse .
    mkdir -p lighthouse-reports
    docker run --rm \
        -v "{{ justfile_directory() }}/lighthouse-reports:/work/acarshub-react/.lighthouseci/reports" \
        ah:lighthouse sh -c 'CHROME_PATH=$(ls -d /ms-playwright/chromium-*/chrome-linux*/chrome | head -1) \
            npx lhci collect'

analyze:
    cd acarshub-react && npm run analyze

# Quality checks
check:
    cd acarshub-react && npm test
    pre-commit run --all-files

# Check for circular import dependencies across all TS subprojects.
#
# Cyclic imports are a whole-project property (not per-file), so this is
# wired into `just ci` rather than into the per-file pre-commit chain.
# Madge respects `tsconfig.json` path aliases via `--ts-config`.
madge:
    @echo "Checking for circular dependencies (types)..."
    npx madge --circular --extensions ts,tsx --ts-config acarshub-types/tsconfig.json acarshub-types/src
    @echo "Checking for circular dependencies (backend)..."
    npx madge --circular --extensions ts,tsx --ts-config acarshub-backend/tsconfig.json acarshub-backend/src
    @echo "Checking for circular dependencies (frontend)..."
    npx madge --circular --extensions ts,tsx --ts-config acarshub-react/tsconfig.json acarshub-react/src

# Verify the Node.js major agrees across Dockerfile, flake.nix, engines and
# workflows. Renovate does not bump `nodejs_NN` in flake.nix, so this is what
# stops a new Node major from merging with the dev shell left behind.
node-major:
    ./scripts/check-node-major.test.sh
    ./scripts/check-node-major.sh

# Full CI-like check (unit/integration tests + linting + formatting)
ci:
    @echo "Checking Node.js major version alignment..."
    just node-major
    @echo "Running TypeScript checks (all projects via project references)..."
    # acarshub-types no longer needs a manual pre-build: it is a composite
    # project referenced by the root solution, so `--build` emits its dist/
    # before the consumers that resolve @acarshub/types against it.
    # NOTE: deliberately NOT `npx tsc` here. `madge` (devDependency, NIT-05) pulls
    # in a transitive typescript@5.x (its own tooling is incompatible with
    # TypeScript 7 — see the tsc pin bump commit) which npm hoists to the
    # *root* node_modules/.bin/tsc, shadowing the 7.x actually pinned by every
    # workspace. `npx tsc` run from repo root would silently type-check with
    # that wrong, older compiler instead of the one CI is actually meant to
    # verify. Invoke a workspace-local tsc explicitly instead — all three
    # workspaces pin the same exact typescript version by policy, so which
    # one's binary drives the multi-project `--build` is arbitrary.
    ./acarshub-backend/node_modules/.bin/tsc --build --force
    @echo "Running frontend build..."
    cd acarshub-react && npm run build
    @echo "Running backend build..."
    cd acarshub-backend && npm run build
    @echo "Running Biome checks..."
    # The flake's biome (on PATH), the same one the pre-commit hook runs.
    biome check --error-on-warnings acarshub-react/ acarshub-backend/
    @echo "Checking for circular import dependencies..."
    just madge
    @echo "Running frontend tests with coverage..."
    cd acarshub-react && npm run test:coverage
    @echo "Running backend tests with coverage..."
    cd acarshub-backend && npm run test:coverage
    @echo "Running pre-commit hooks..."
    pre-commit run --all-files
    @echo "✅ All checks passed!"

# Full CI + E2E tests — uses Docker-based Playwright (all browsers)
ci-e2e:
    @echo "Running all CI checks..."
    just ci
    @echo "Running E2E tests (Docker Playwright)..."
    just test-e2e-docker
    @echo "✅ All checks and E2E tests passed!"

# Run Playwright E2E tests inside Docker (supports Chromium + Firefox + WebKit)
#
# Builds a self-contained Docker image (Dockerfile.e2e) that includes the
# full monorepo dependencies, a VITE_E2E=true production build of the React
# app, and the official Playwright browser binaries.  playwright.config.ts
# starts `vite preview` automatically as the webServer when
# PLAYWRIGHT_DOCKER=true (already set in the image ENV), so no host-side
# server or mounted node_modules are needed.
#
# Docker's layer cache means the npm ci layer is only re-run when

# package-lock.json changes; subsequent runs only rebuild changed source.
test-e2e-docker:
    @echo "Building E2E test image (Dockerfile.e2e)..."
    docker build -f Dockerfile.e2e -t ah:e2e .
    @echo "Running Playwright in Docker (all browsers)..."
    docker run --rm -e CI=true ah:e2e
    @echo "✅ E2E tests passed!"

# Debug runner for E2E tests — no CI mode so retries=0 and workers run in parallel.
# Reuses the ah:e2e image built by test-e2e-docker; rebuilds it first so the
# image reflects the latest source.
#

# Accepts extra Playwright args via ARGS (e.g. just test-e2e-docker-debug --grep "smoke").
test-e2e-docker-debug *ARGS='':
    @echo "Building E2E test image (Dockerfile.e2e)..."
    docker build -f Dockerfile.e2e -t ah:e2e .
    @echo "Running Playwright in Docker (debug mode, no retries)..."
    docker run --rm ah:e2e npx playwright test --reporter=line {{ ARGS }}
    @echo "✅ E2E tests done!"

# Build the test Docker image (ah:test) from Dockerfile

# Must be run before just test-e2e-fullstack
build-test-image:
    @echo "Building test Docker image (ah:test) from Dockerfile..."
    docker build -f Dockerfile -t ah:test .
    @echo "✅ Test image built: ah:test"

# Run full-stack integration E2E tests via Docker Compose

# Requires the production Docker image to be built first: just build-test-image
test-e2e-fullstack:
    #!/usr/bin/env bash
    set -uo pipefail
    echo "Running full-stack E2E tests via Docker Compose..."
    # Start backend infrastructure in detached mode.
    # playwright is NOT started here — docker compose run below returns the
    # moment the test suite finishes.  The old `up --abort-on-container-exit`
    # pattern hangs on Compose v5 when the playwright container exits with
    # code 0 (success) because v5 only aborts on non-zero exits.
    docker compose -f docker-compose.test.yml up -d db-init backend
    # Run the integration test suite.  `run` respects the
    # `depends_on: backend: condition: service_healthy` declared in the
    # playwright service, so it waits for the backend healthcheck to pass
    # before executing the test command.  The container is removed on exit
    # (--rm) and the exit code is returned directly.
    EXIT_CODE=0
    docker compose -f docker-compose.test.yml run --rm playwright || EXIT_CODE=$?
    # Tear down all containers.  Volumes are intentionally kept:
    #   acarshub-test-db          — db-init overwrites it with a clean seed on
    #                               the next run, so no wipe needed here.
    #   acarshub-integration-*    — node_modules cache; avoids a full npm ci on
    #                               every run (shaves ~30 s off subsequent runs).
    docker compose -f docker-compose.test.yml down --timeout 5
    if [ "$EXIT_CODE" -ne 0 ]; then
        echo "❌ Full-stack E2E tests FAILED (exit code: $EXIT_CODE)"
        exit "$EXIT_CODE"
    fi
    echo "✅ Full-stack E2E tests passed!"

# Generate test fixture data (requires rrdtool — available in Nix dev env)

# Run seed-test-rrd once and commit the resulting test-fixtures/test.rrd file.
seed-test-rrd:
    @echo "Generating RRD fixture (72h of 1-min data across all 4 archive resolutions)..."
    cd acarshub-backend && npx tsx scripts/generate-test-rrd.ts
    @echo "✅ RRD fixture written to test-fixtures/test.rrd — review and commit"

# Generate seed SQLite database from JSONL fixture files
seed-test-db:
    @echo "Generating test seed database from fixture JSONL files..."
    cd acarshub-backend && npx tsx scripts/seed-test-db.ts
    @echo "✅ Seed database written to test-fixtures/seed.db"

# Regenerate all test fixture data
seed-all:
    just seed-test-rrd
    just seed-test-db
    @echo "✅ All test fixtures generated — review and commit changes to test-fixtures/"

# Prepare for commit
add:
    git add -A

actually-commit:
    git commit -S

commit: && add ci-e2e actually-commit
