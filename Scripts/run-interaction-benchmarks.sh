#!/usr/bin/env bash
set -euo pipefail

# Interaction latency benchmark against a copy of a real library (opt-in).
#
#   NEOANKI_BENCH_LIBRARY=/path/to/neoanki2.sqlite ./Scripts/run-interaction-benchmarks.sh
#
# Optional:
#   NEOANKI_BENCH_MEDIA=/path/to/media    clone a media folder beside the copy
#   NEOANKI_BENCH_ITERATIONS=20           timed iterations per interaction
#   NEOANKI_BENCH_WARMUPS=2               discarded warm-up iterations
#   NEOANKI_BENCH_ONLY="Grade,Browse"     run only interactions whose names contain these
#   NEOANKI_BENCH_OUTPUT=path.json        results file (default .build/performance/interaction-bench.json)
#   NEOANKI_BENCH_CONFIGURATION=debug     build configuration (default release)
#
# The library is cloned into a private temporary folder for each run and
# deleted afterwards; the source file is never opened. Release builds use
# -enable-testing for @testable access and define DEBUG so the Mac test target's
# UI-test seams compile. No benchmarked model, repository, or store path has
# DEBUG-only code, and optimization (-O, whole module) is unchanged.

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

if [[ -z "${NEOANKI_BENCH_LIBRARY:-}" ]]; then
  echo "Set NEOANKI_BENCH_LIBRARY to a library .sqlite file to benchmark." >&2
  exit 2
fi
if [[ ! -f "$NEOANKI_BENCH_LIBRARY" ]]; then
  echo "No library at $NEOANKI_BENCH_LIBRARY" >&2
  exit 2
fi

configuration="${NEOANKI_BENCH_CONFIGURATION:-release}"
export NEOANKI_BENCH_OUTPUT="${NEOANKI_BENCH_OUTPUT:-$ROOT/.build/performance/interaction-bench.json}"
mkdir -p "$(dirname "$NEOANKI_BENCH_OUTPUT")"

flags=(-c "$configuration")
if [[ "$configuration" == release ]]; then
  flags+=(-Xswiftc -enable-testing -Xswiftc -DDEBUG)
fi

swift test "${flags[@]}" --filter 'benchRealLibraryInteractions' 2>&1 \
  | grep -E '^(neoanki-bench|\| |✘|✔|Test run|error)' || true
echo "Results: $NEOANKI_BENCH_OUTPUT"
