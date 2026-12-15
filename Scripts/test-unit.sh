#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

usage() {
  echo "Usage: Scripts/test-unit.sh [app|core|tooling|chrome] [--skip-build]"
}

lane="${1:-all}"
skip_build="${2:-}"
case "$lane" in
  --help|-h) usage; exit 0 ;;
  all|app|core|tooling|chrome) ;;
  *) usage >&2; exit 2 ;;
esac
if [[ $# -gt 2 || ( -n "$skip_build" && ( "$skip_build" != --skip-build || ! "$lane" =~ ^(app|core)$ ) ) ]]; then
  usage >&2
  exit 2
fi

build_root="${NEOANKI_UNIT_BUILD_ROOT:-$ROOT/.build}"

run_swift() {
  local package="$1" path="$2" filter="$3"
  shift 3
  local build_flags=(--disable-index-store)
  if [[ "$skip_build" == --skip-build ]]; then
    build_flags=(--skip-build)
  fi
  # A deadlocked async test would otherwise leave validation waiting forever.
  python3 "$ROOT/Scripts/run-with-stall-watchdog.py" -- xcrun swift test "${build_flags[@]}" \
    --package-path "$path" --scratch-path "$build_root/ci-unit-$package" \
    --filter "$filter" "$@"
}

app() {
  # Keep the focused sync regressions. The generated campaigns and full-scale
  # bulk CloudKit simulations run in extended validation (test-fast, test-sync).
  run_swift app . . --parallel --skip 'generatedFaultCampaign|randomizedThreeDeviceConvergence|fullScaleBulk'
  # The Chrome companion's headless Chromium smoke test links its fixture API
  # from the products these tests just compiled.
  NEOANKI_CHROME_FIXTURE_SCRATCH_PATH="$build_root/ci-unit-app" bash Scripts/test-chrome-integration.sh
}

core() {
  # Keep database-heavy fixtures from competing for a hosted runner's disk.
  # The individual tests still exercise concurrency within their fixtures.
  run_swift core NeoAnkiCore 'NeoAnkiCoreTests|NeoAnkiFSRSTests' --no-parallel
}

chrome() {
  cd Extensions/Chrome
  node --test tests/*.test.js
}

python_suites() {
  local suite
  for suite in "$@"; do
    python3 "Scripts/test-$suite.py"
  done
}

tooling_release() {
  python_suites release deploy-iphone release-ios release-macos-app-store \
    macos-signing macos-testflight
  bash Scripts/test-github-read-retry.sh
}

tooling_ios() {
  python_suites ios-background-refresh ios-app-icon-badge
}

tooling_checks() {
  python_suites sync-test-sensitivity editor-test-sensitivity \
    performance-runner validate-architecture
  # Module boundaries are part of the PR gate, not only the checker's self-tests.
  bash Scripts/validate-architecture.sh
  python3 -m unittest discover -s Scripts/tests -p 'test_*.py'
  # Dictionary adapters and data selection (Tools/VocabularySources), with inline samples only.
  python3 -m unittest discover -s Tools/VocabularySources/tests -p 'test_*.py'
}

run_parallel() {
  local log_dir job index status=0
  local jobs=("$@") pids=()
  mkdir -p "$build_root/unit-test-logs"
  log_dir="$(mktemp -d "$build_root/unit-test-logs/run.XXXXXX")"
  echo "Running ${jobs[*]} in parallel. Logs: $log_dir"
  for job in "${jobs[@]}"; do
    ( "$job" ) > "$log_dir/$job.log" 2>&1 &
    pids+=("$!")
  done
  for index in "${!jobs[@]}"; do
    job="${jobs[$index]}"
    if wait "${pids[$index]}"; then
      echo "$job passed."
    else
      status=1
      echo "$job failed. See $log_dir/$job.log." >&2
      cat "$log_dir/$job.log" >&2
    fi
  done
  return "$status"
}

tooling() {
  run_parallel tooling_release tooling_ios tooling_checks
}

if [[ "$lane" == all ]]; then
  run_parallel app core tooling chrome
else
  "$lane"
fi
