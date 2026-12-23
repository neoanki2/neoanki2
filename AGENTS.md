# Project agent instructions

## Reuse item types

- Before adding, importing, or generating items for any NeoAnki2 deck, list
  existing item types and check the target deck's effective types, including
  inherited ones. Reuse an existing type by ID when its fields, Card setups,
  and answer behavior fit. Attach the same definition if the deck needs it.
- Ask the user for explicit approval before creating any new item type,
  including through an import or generation workflow. Explain which existing
  type is closest and which requirement it cannot meet. A new deck, unit,
  source, or batch on its own does not justify a new type.
- In the completion summary, name the item type and ID used.

## Supported headless workflow

- Build: `swift build`
- PR unit-test gate: `./Scripts/test-unit.sh`
- Broader headless verification: `./Scripts/test-fast.sh`
- API contracts: `swift test --filter NeoAnkiAPITests --parallel`
- API reference freshness: `swift run neoanki-api-reference check`
- Documentation: `swift Scripts/validate-docs.swift`
- Contributor guide: `docs/user/developer/index.md`

Keep the repository's pre-push hook enabled with
`./Scripts/install-git-hooks.sh`. It validates the clean
commit being pushed against current GitHub main with the full PR unit suites,
strict documentation, and rendered Pages and API checks when affected. Use the
pinned app CI Xcode build and wait for validation to pass before pushing.

Preserve unrelated working-tree changes. API changes must update the typed
endpoint registry, tests, and generated `docs/api/` artifacts together.

## Working copies

- Work only in this main checkout. Never create a Git worktree, clone, or
  other isolated checkout unless the user explicitly requests one in the
  current conversation. Use branches, commits, or a uniquely named stash
  instead, and preserve unrelated working-tree changes when switching.
- The only exception is the detached source worktree that
  `./Scripts/release.sh` itself pins under `.build/releases/VERSION/source`;
  do not create others for releases, and remove it during release cleanup.
- Release history, receipts, and production debug symbols live in this
  checkout's `.build/releases/`. Do not move or delete them.

## GitHub check failures

- Do not rerun an unchanged failed check to obtain a green result.
- Diagnose the failure and fix the application, test, or workflow before a new
  validation run. Replace timing assumptions with observable readiness and
  deterministic fixtures; do not mask assertion failures with retries.
- Harden a flaky check or remove it. Preserve meaningful coverage when possible
  and report any coverage removed.

## Release workflow

- `./Scripts/release.sh` is the only release command. It detects changed app
  inputs and publishes iOS, Mac App Store, and Homebrew together when affected.
  iOS-only changes publish only iOS; Mac-only changes publish Mac Store and
  Homebrew; shared app dependencies publish all three. Docs/tests/release tooling
  alone do not trigger app publication.
- All artifacts in a release use one shared marketing version and build number.
  Unchanged platforms retain their previous version and skip that release number.
  `.release/baseline.json` bootstraps the migration; the GitHub release asset
  `release-state.json` is the ongoing per-channel baseline and checkpoint.
- Current local changes are release input. Commit and merge them into `main`
  before invoking publication; a queued auto-merge is insufficient. The command
  requires a clean checkout matching remote `main`, records that main revision,
  and rejects old branch-built candidates on resume. It captures an immutable
  worktree, reuses the passing pre-push validation of the exact tree or runs the affected
  headless checks when that evidence is missing, builds affected artifacts in
  parallel, uploads/submits Store builds with automatic release, and updates the
  official Homebrew cask. Apple processing/review and public availability are
  reported separately. Actual simultaneous Store availability cannot be promised.
- Preview with `./Scripts/release.sh --plan`. Resume the exact saved version with
  `./Scripts/release.sh --resume VERSION`; inspect with `--status`. Never repeat an
  uncertain upload, overwrite a reserved version, or downgrade a published channel.
- Developer ID, production CloudKit, accepted Mac notarization, App Store
  distribution signing, archive/privacy validation, and Apple processing remain
  required. Never weaken signing or strip quarantine to speed up publication.
- Do not run GUI journeys, screenshot captures, fresh browser privacy reviews,
  physical-device acceptance, or independent review ceremonies as routine release
  gates. Run focused additional checks only for a relevant change or an explicit
  request. Preserve Apple's written rejection before claiming its issues fixed.
- Use authenticated `gh` for GitHub and the official App Store Connect API through
  saved credentials. Publication does not install TestFlight or touch Store app
  containers. A release request also authorizes the controller's Homebrew
  upgrade of this Mac. After Homebrew publication, `release.sh` refreshes the tap
  and asks a running NeoAnki2 to quit (it never kills it). It upgrades the cask,
  verifies the version, signature, and notarization, launches NeoAnki2 exactly
  once, and writes `mac-upgrade.json`. Do not repeat these steps by hand. If the
  run reports `mac:`, fix the cause and resume. Report local installation
  separately from Store submission and public availability.
- Once uploads are done, the command hands Apple processing and Store submission
  to a detached `--background-submission` run and returns
  (`RELEASE_APPLE_SUBMISSION=background`, log in `submission.log`). Report that
  submission is in progress rather than waiting for it. Check
  `./Scripts/release.sh --status` or that log when asked.
- Every release also installs the latest released iOS version on the user's
  paired iPhone through `./Scripts/deploy-iphone.sh` and verifies the version
  reported by the device. Do not launch the app as an installation gate.
  The controller signs the iOS Store archive's app for the phone; Mac-only
  releases build the latest released iOS version from pinned source rather than
  inventing a new one. Use `--device NAME_OR_IDENTIFIER` if multiple iPhones are available.
  Build/sign without the phone. The signed update installs as soon as it is
  ready, while Apple processes the Store uploads; do not wait for Store
  submission. Finish CI and phone preparation before asking for any phone
  interaction. The installer automatically
  uses an available wired/wireless paired phone, skips an already-current app,
  and waits for connection only after the signed update is ready. Do not ask for
  an early unlock, a readiness confirmation, or keeping the phone awake during
  builds. Ask for an unlock only when Apple reports it is actually required.
  Resume reuses the signed package; successful installation followed by failed
  verification resumes verification alone. Preserve successful publication and
  device receipts; never repeat an installation with an uncertain outcome.
  Release completion requires both the
  applicable Mac upgrade and the verified iPhone installation.
- The controller cleans each successful release automatically once publication
  and both local installations are verified (`RELEASE_CLEANUP=complete`). It
  keeps receipts, original logs, and production debug symbols. Do not clean up by
  hand. On `RELEASE_CLEANUP_ERROR`, fix the cause and run
  `python3 Scripts/release_cleanup.py VERSION`.
- Read `docs/RELEASING.md` for the workflow and recovery rules. Retired release
  entry points must not be used to allocate independent versions or bypass state.

## iPhone deployment

- A request to deploy, install, or update NeoAnki2 on a physical iPhone runs
  `./Scripts/deploy-iphone.sh` directly; see `.codex/skills/deploy-iphone/SKILL.md`.
- Current local changes are deployment input. The command builds, signs using
  saved local certificate/key material in a disposable Keychain, installs as
  an update, and verifies the device-reported version without launching the app.
  Preparation needs no connected phone. It does not publish or reset app data.
- Do not ask for Mac, Apple ID, or Keychain passwords or unlock the existing
  `NeoAnki2-signing` Keychain. The command owns temporary signing and cleanup.
- If there are multiple available iPhones and the user did not select one,
  ask for the target; report other genuine device/signing blockers directly.
- Use `--prepare-only` when validating this workflow without another install.
- Preserve and report the emitted `IPHONE_DEPLOY_*` telemetry.

## Desktop isolation

- Do not launch, control, capture, or otherwise interact with the user's desktop or graphical applications.
- Use headless command-line and test workflows only.
- If verification requires GUI automation, Accessibility, Screen Recording, or opening a window, report it as blocked instead of attempting a manual fallback.
- Exception: CLI-only `xcodebuild`/XCTest UI automation may boot, test, and delete a uniquely named, disposable Simulator device. Simulator-contained XCTest screenshots, recordings, and result bundles are allowed, but do not open or control Simulator.app, use an existing or user-managed Simulator device, request host Accessibility or Screen Recording access, or capture or interact with the host desktop. Clean up the disposable device even when verification fails.
- Exception: an installation, upgrade, or release request authorizes terminating NeoAnki2 if needed for a safe local upgrade and launching it exactly once after the upgrade completes. Do not perform any other GUI interaction or relaunch it more than once.
