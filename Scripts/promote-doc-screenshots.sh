#!/usr/bin/env bash
# Promote hand-taken documentation screenshots into docs/assets/screenshots.
#
# Usage: Scripts/promote-doc-screenshots.sh [--source-sha SHA]
#          [--scenario NAME.png=TEXT]... <directory-or-png>...
#
# Each PNG must be named after a screenshot that docs/features.json references
# (for example study-answer.png). Any subset may be promoted. For each image the
# script checks the PNG (8-bit RGBA, at least 1024 x 674, transparent window
# corners), copies it, and rewrites that image's manifest entry with its
# dimensions, SHA-256, the source revision it shows, and the capture time.
# Other entries are left unchanged. A screenshot new to the manifest needs a
# --scenario describing what it shows.
#
# --source-sha defaults to HEAD: the commit of the build that was
# photographed. Never edit checksums or provenance in the manifest by hand.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SOURCE_SHA=""
SCENARIOS=()
INPUTS=()

usage() {
  sed -n '4,5p' "$0" | sed 's/^# \{0,1\}//' >&2
  exit 2
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --source-sha) [[ $# -ge 2 ]] || usage; SOURCE_SHA="$2"; shift 2 ;;
    --scenario) [[ $# -ge 2 ]] || usage; SCENARIOS+=("$2"); shift 2 ;;
    -h|--help) usage ;;
    -*) echo "Unknown option: $1" >&2; usage ;;
    *) INPUTS+=("$1"); shift ;;
  esac
done
[[ ${#INPUTS[@]} -gt 0 ]] || usage

if [[ -z "$SOURCE_SHA" ]]; then
  SOURCE_SHA="$(git -C "$ROOT" rev-parse HEAD)"
  if [[ -n "$(git -C "$ROOT" status --porcelain -- Sources Platforms NeoAnkiCore/Sources)" ]]; then
    echo "warning: app sources have uncommitted changes; the manifest records HEAD ($SOURCE_SHA)" >&2
  fi
else
  SOURCE_SHA="$(git -C "$ROOT" rev-parse --verify "$SOURCE_SHA^{commit}")"
fi

python3 -I - "$ROOT" "$SOURCE_SHA" "${#SCENARIOS[@]}" "${SCENARIOS[@]+"${SCENARIOS[@]}"}" "${INPUTS[@]}" <<'PY'
import datetime
import hashlib
import json
import pathlib
import shutil
import struct
import subprocess
import sys

root = pathlib.Path(sys.argv[1])
source_sha = sys.argv[2]
scenario_count = int(sys.argv[3])
scenario_args = sys.argv[4:4 + scenario_count]
inputs = [pathlib.Path(value) for value in sys.argv[4 + scenario_count:]]

destination = root / "docs/assets/screenshots"
manifest_path = destination / "manifest.json"
features = json.loads((root / "docs/features.json").read_text(encoding="utf-8"))
documented = {
    pathlib.PurePosixPath(feature["screenshot"]).name
    for feature in features["features"]
    if feature.get("screenshot")
}
manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
entries = {entry["filename"]: entry for entry in manifest["screenshots"]}

scenarios = {}
for value in scenario_args:
    name, separator, text = value.partition("=")
    if not separator or not text.strip():
        raise SystemExit(f"--scenario must be NAME.png=TEXT, got: {value}")
    scenarios[name] = text.strip()

images = []
for path in inputs:
    if path.is_dir():
        images.extend(sorted(path.glob("*.png")))
    elif path.suffix == ".png" and path.is_file():
        images.append(path)
    else:
        raise SystemExit(f"Not a PNG or a directory: {path}")
if not images:
    raise SystemExit("No PNG files to promote")
names = [image.name for image in images]
if len(set(names)) != len(names):
    raise SystemExit("The same screenshot name was given more than once")
unknown = sorted(set(names) - documented)
if unknown:
    raise SystemExit(
        "Not referenced by docs/features.json: " + ", ".join(unknown)
        + ". Add the feature's \"screenshot\" first."
    )
stray = sorted(set(scenarios) - set(names))
if stray:
    raise SystemExit("--scenario given for screenshots not being promoted: " + ", ".join(stray))

captured_at = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
for image in images:
    data = image.read_bytes()
    if len(data) < 24 or data[:8] != b"\x89PNG\r\n\x1a\n":
        raise SystemExit(f"{image} is not a PNG")
    width, height = struct.unpack(">II", data[16:24])
    if width < 1024 or height < 674:
        raise SystemExit(f"{image.name} is {width}x{height}; the minimum is 1024x674")
    corners = subprocess.run(
        [sys.executable, "-I", str(root / "Scripts/validate-doc-image.py"), str(image)],
        capture_output=True, text=True,
    )
    if corners.returncode != 0:
        raise SystemExit(
            f"{image.name} must be an 8-bit RGBA capture of the window alone, with "
            f"transparent rounded corners and no shadow. {corners.stderr.strip()}"
        )
    previous = entries.get(image.name, {})
    scenario = scenarios.get(image.name) or previous.get("scenario")
    if not scenario:
        raise SystemExit(f"{image.name} is new to the manifest; pass --scenario {image.name}=TEXT")
    # Identifiers were proved visible by the retired capture harness; a hand
    # capture proves none, so they are not carried over.
    entries[image.name] = {
        "capturedAt": captured_at,
        "filename": image.name,
        "height": height,
        "scenario": scenario,
        "sha256": hashlib.sha256(data).hexdigest(),
        "sourceSHA": source_sha,
        "width": width,
    }
    shutil.copyfile(image, destination / image.name)

manifest["screenshots"] = [entries[name] for name in sorted(entries)]
manifest_path.write_text(
    json.dumps(manifest, indent=2, sort_keys=True, separators=(",", " : ")) + "\n",
    encoding="utf-8",
)
print(f"Promoted {len(images)} screenshot(s) into docs/assets/screenshots at {source_sha[:12]}:")
for name in sorted(names):
    print(f"  {name}")
PY
