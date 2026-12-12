#!/usr/bin/env bash
# Headless Chromium release checks for the Chrome companion (Reading Mode and sentence mining),
# run against the local neoanki-chrome-fixture API. No desktop interaction:
# Playwright launches a headless browser with the unpacked extension.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT/Extensions/Chrome"

echo "node $(node --version)"
npm ci --no-audit --no-fund
npx playwright install chromium --no-shell
npm run test:integration
