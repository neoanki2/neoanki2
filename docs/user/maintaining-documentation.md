---
title: Maintaining this documentation
description: Keep guides, high-risk claims, feature coverage, screenshots, and rendered pages synchronized with product behavior.
audience: developer
parent: Developer Guide
---

# Maintaining this documentation

NeoAnki2 keeps user documentation beside the behavior it describes. Explanatory
articles are intentionally hand-written; a manifest and tests keep their
coverage verifiable.

## When product behavior changes

1. Update the relevant article under `docs/user/`.
2. Update `docs/features.json` if ownership, implementation files, tests, or
   screenshot coverage changed.
3. If a format, limit, compatibility requirement, storage location, scheduling
   default, or destructive consequence changed, update `docs/claims.json` and
   its production-backed test.
4. Regenerate the feature index:

   ```bash
   swift Scripts/validate-docs.swift --write
   ```

5. Run the fast checks:

   ```bash
   ./Scripts/test-fast.sh
   ```

On pull requests, a mapped source change must update its specific article.
Changing an unrelated feature record does not bypass this check. The inventory
boundary in `docs/features.json` also scans user-facing source and test roots
for unmapped files with stable UI markers. Add a narrow exclusion only for
non-product infrastructure such as the documentation claims tests.

`requiredScreenshotFeatureIDs` is the explicit minimum visual-evidence set.
Every listed feature must name a screenshot. With `--require-screenshots --check-screenshot-freshness`, the
validator also compares each image's source SHA with the current tree and
warns when any source owned by that feature changed after capture. The warning
is advisory: decide whether the picture still matches the app, and replace it
if not. Updating a hash or timestamp without taking a new screenshot is never a
refresh.

When a mapped source diff is exclusively debug-only test infrastructure and
does not change production behavior, record the reviewed files and reason in
`docs/infrastructure-change-review.json` with `schemaVersion` 2, then record the
`contentSHA256` that
`swift Scripts/validate-docs.swift --print-infrastructure-review-digest --base-ref origin/main`
prints. The digest covers each reviewed file's mode and Git blob ID at the
merge base and at `HEAD`, so it is identical on every machine and Git version.
The validator accepts the review only when that file changes in the pull
request and its digest matches. Any later source edit invalidates the review.

## High-risk factual claims

`docs/claims.json` records facts where stale prose could cause failed imports,
data loss, incompatible builds, or incorrect scheduling expectations. Core and
app unit tests decode the registry and compare checkable values with production
constants, including media/import limits, portable format version, FSRS
defaults, storage location, and package requirements.

When adding a claim:

1. Give it one owning user article and the production source of truth.
2. Prefer a named production constant over copying a literal into a test.
3. Add a test comparison for values that code can expose.
4. For behavioral claims that cannot be a constant, cite the focused behavior
   test and keep the article's consequence and recovery language explicit.

## Review ownership and release triggers

The contributor changing user-visible behavior owns the matching article,
claim, feature record, and screenshot scenario in the same pull request.
Review documentation whenever a UI label, command, shortcut, format, limit,
default, file location, compatibility requirement, error, destructive action,
or accessibility behavior changes. Before release, the documentation workflow
verifies the rendered site, source revision label, screenshot provenance, and
support path for the exact pull-request revision.

## Refresh screenshots

Screenshots are taken by hand. No test, script, or CI job captures them, and
automatic gates validate only the committed PNGs, dimensions, checksums,
provenance metadata, and display caps. The contributor changing UI owns
deciding whether its images need replacing.

Take a screenshot this way:

1. Build the Mac app from the commit you want to show (for example with
   `Scripts/build-test-app.sh`, whose debug app coexists with an installed
   release) and open it on a disposable library, never your own. Recreate the
   feature's scenario, which the screenshot's `scenario` in
   `docs/assets/screenshots/manifest.json` describes.
2. Use dark appearance and a window about 1024 points wide and at least 674
   points tall.
3. Capture the window alone, without its shadow: press Shift-Command-4, then
   Space, then Option-click the window, or run `screencapture -i -w -o FILE.png`.
   This keeps the transparent rounded corners the validator requires and
   leaves out the desktop, Dock, and menu bar.
4. A Retina display captures twice the window's size. Scale the image to the
   published 1024-pixel width with `sips --resampleWidth 1024 FILE.png`.
5. Name the file after the screenshot it replaces (for example
   `study-answer.png`) and promote it:

```bash
./Scripts/promote-doc-screenshots.sh ~/Desktop/study-answer.png
swift Scripts/validate-docs.swift --require-screenshots
```

Promotion accepts PNG files or a directory of them, and any subset of the
documented screenshots. It rejects a name no feature in `docs/features.json`
references, an image smaller than 1024 × 674 pixels, and one that is not an
8-bit RGBA window capture with transparent corners. For each image it copies
the file into `docs/assets/screenshots/` and rewrites that image's manifest
entry with its dimensions, SHA-256, capture time, and source revision
(`HEAD`, or `--source-sha SHA` if you photographed another commit). Other
entries are unchanged. A screenshot new to the manifest needs
`--scenario NAME.png="what it shows"`. Never edit `sourceSHA`, timestamps, or
checksums by hand. Review and commit the images and the manifest together.

Entries promoted as a whole set by the retired capture harness share the
manifest's top-level `sourceSHA` and `capturedAt`, and list the
`expectedVisibleIdentifiers` the harness proved visible. A hand-taken
screenshot records its own `sourceSHA` and `capturedAt` and has no
identifiers.

Published captures are 1024 physical pixels wide. The site caps their rendered
width to 512 CSS pixels on 2x displays and 341 CSS pixels on 3x displays, so a
browser never has to enlarge screenshot pixels on Retina screens. The required
documentation gate verifies those density caps against every manifest entry.

## What is generated

`docs/features.md` is generated from the feature manifest. `docs/api/` is
generated from the typed HTTP endpoint registry and schema catalog with:

```bash
swift run neoanki-api-reference generate
```

User instructions, format specifications, and troubleshooting guidance remain
curated because source metadata cannot capture workflow context, limitations,
or user-facing recovery language reliably.

Every documentation pull request builds Jekyll and runs the rendered-site
crawler. The crawler checks internal routes and fragments, assets, canonical
metadata, heading order, image alternatives, duplicate IDs, language, and
landmarks. The stable **Documentation and screenshot gate** job runs on every
pull request so branch protection can require one status regardless of changed
paths.

The only canonical public content site is `https://neoanki2.github.io/`. The
`neoanki2/neoanki2.github.io` deployment builds this repository's `docs/`
directory at the root URL. This repository's own Pages deployment contains
only route-preserving redirects from the legacy `/neoanki2` project URL and is
validated to contain no copied documentation assets. Deployment remains
restricted to `main`; the footer identifies the exact source revision and UTC
publication time used for the canonical build.
