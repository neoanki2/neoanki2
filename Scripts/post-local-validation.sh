#!/usr/bin/env bash
# Records a passing pre-push validation as the "Local validation" commit status
# that branch protection requires before merging into main, and that the
# release controller accepts as unit-test evidence for the commit's tree.
# Only a commit with a pass receipt from Scripts/githooks/pre-push is posted.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
REPOSITORY=neoanki2/neoanki2
CONTEXT="Local validation"
commit="${1:?Usage: Scripts/post-local-validation.sh COMMIT}"
receipt="$ROOT/.build/local-validation/$commit.passed"
wait_seconds="${NEOANKI_VALIDATION_STATUS_WAIT:-600}"

[[ -f "$receipt" ]] || { echo "No passing pre-push validation is recorded for $commit." >&2; exit 1; }
read -r tree xcode_build < "$receipt"
[[ "$(git -C "$ROOT" rev-parse "$commit^{tree}")" == "$tree" ]] \
  || { echo "The validation receipt for $commit names a different tree." >&2; exit 1; }

deadline=$((SECONDS + wait_seconds))
until gh api "repos/$REPOSITORY/commits/$commit" --silent 2> /dev/null; do
  if (( SECONDS >= deadline )); then
    echo "$commit did not reach GitHub within $wait_seconds s; the push may have failed. No status posted." >&2
    exit 1
  fi
  sleep 5
done
gh api "repos/$REPOSITORY/statuses/$commit" --silent \
  -f state=success -f context="$CONTEXT" \
  -f description="Pre-push checks passed on Xcode $xcode_build for tree ${tree:0:12}"
echo "Posted $CONTEXT for $commit."
