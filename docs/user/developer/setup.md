---
title: Development setup
description: Prepare a Swift 6 checkout and build NeoAnki2 for macOS or iOS.
audience: developer
parent: Developer Guide
permalink: /user/developer/setup/
---

# Development setup

## Requirements

- macOS 14 or newer;
- Git; and
- Xcode or Xcode Command Line Tools with Swift tools 6.0 or newer; and
- the iOS 17 SDK or newer for iPhone, iPad, and widget builds.

Verify the command-line environment:

```bash
sw_vers -productVersion
xcode-select -p
swift --version
git --version
```

Clone the repository and enter its root:

```bash
git clone https://github.com/neoanki2/neoanki2.git
cd neoanki2
```

## Build without opening an app window

The supported headless package build is:

```bash
swift build
```

Run the executable attached to Terminal only when interactive app verification
is required:

```bash
./Scripts/run-app.sh cli
```

The bundled app path, `./Scripts/run-app.sh`, opens a macOS window and is not
required for model, contract, or documentation changes.

Build the iPhone/iPad app and widget without signing:

```bash
./Scripts/build-ios.sh
```

Device, CloudKit, widget, and TestFlight work additionally requires the Apple
identifiers and provisioning described in the
[iOS release checklist]({{ '/IOS_RELEASE/' | relative_url }}).

To deploy current local changes directly to a paired physical iPhone:

```bash
./Scripts/deploy-iphone.sh
```

The command uses saved signing material in
`~/Library/Application Support/NeoAnki2 Signing/`, builds Release, signs the app
and widget in a disposable Keychain, installs as an update, and verifies the
device-reported version. Outside a release it uses the newest iOS version in
this checkout's release receipts and the Git revision count as the build, as
local Mac installs do, so the phone shows a real version that the next release
still updates. It does not launch the app as an installation gate.
It leaves existing Keychains and app data intact and does not publish a release.
Use `--device NAME_OR_IDENTIFIER` when multiple iPhones are available, or
`--prepare-only` to build and sign without a connected phone. It waits for a
connection only after preparation; an available wired/wireless phone is detected
automatically. `--resume OUTPUT_DIRECTORY` delivers a retained signed package
without rebuilding, and `--wait-seconds 0` checks for a connection once. Logs and receipts are
written to `.build/iphone-deploy/`.

## Configure Cloudflare Workers AI

NeoAnki can generate examples through a developer-operated Cloudflare Worker.
The Worker calls Workers AI through its Cloudflare binding. Cloudflare authorizes
the inference call through that binding, so the app and Worker runtime need no
API token.

For deployment from a Mac, sign in with Wrangler OAuth. The following commands
require Wrangler to protect its OAuth credentials with macOS Keychain.

```bash
cd Workers/Examples
CLOUDFLARE_AUTH_USE_KEYRING=true npx wrangler@4.157.0 login --use-keyring
CLOUDFLARE_AUTH_USE_KEYRING=true npx wrangler@4.157.0 deploy
```

For automated deployment, store a token created from the **Edit Cloudflare
Workers** template and scoped to the deployment account in the CI secret store.
Provide `CLOUDFLARE_API_TOKEN` and `CLOUDFLARE_ACCOUNT_ID` to the Worker deployment
step only. The Apple and Homebrew builds need only `NEOANKI_WORKERS_AI_URL`.
See [Cloudflare's CI deployment guide](https://developers.cloudflare.com/workers/ci-cd/external-cicd/github-actions/).

The Worker uses its AI binding to run Gemma 4 26B. It applies a per-IP rate
limit and reserves at most `REQUESTS_PER_DAY` model calls across all users per
UTC day. The default is 1,000. Adjust it in `wrangler.toml` to fit the Cloudflare
account's limits. A correction can use a second call. Run the Worker tests
with `node --test worker.test.mjs` using Node.js 22.13 or newer.

Set `NEOANKI_WORKERS_AI_URL` to the public HTTPS address printed by Wrangler
with `/v1/examples` appended. `Scripts/build-ios.sh`, `Scripts/install-app.sh`,
and the Homebrew artifact build take this variable from the environment. For
Xcode builds, including store archives and the iPhone deployment script,
export `XCODE_XCCONFIG_FILE` with the absolute path to a file containing the
following setting. The `$()` keeps Xcode from reading `//` as a comment.

```xcconfig
NEOANKI_WORKERS_AI_URL = https:/$()/neoanki-examples.your-subdomain.workers.dev/v1/examples
```

The app bundle contains the public endpoint URL. Wrangler credentials stay in
the deployment environment. Users can opt in from Settings after installing a
build with the endpoint configured.

## Study analytics

Deploy the study analytics Worker from `Workers/StudyAnalytics` with Wrangler
using the same Cloudflare account setup as the example Worker above. It uses
a SQLite-backed Durable Object and creates its storage on first use.

```bash
cd Workers/StudyAnalytics
node --test worker.test.mjs
CLOUDFLARE_AUTH_USE_KEYRING=true npx wrangler@4.157.0 deploy
CLOUDFLARE_AUTH_USE_KEYRING=true npx wrangler@4.157.0 secret put STUDY_REPORT_TOKEN
```

Set `STUDY_REPORT_TOKEN` to 32 random bytes encoded as lowercase hex. Keep the
token in your local secret store and the Worker secret. App builds need only
the public collector URL.

Set `NEOANKI_STUDY_ANALYTICS_URL` to the Worker HTTPS address with
`/v1/study-counts` appended. Export it for the Homebrew artifact build,
`Scripts/install-app.sh`, or `Scripts/build-ios.sh`. For Xcode store archives
and physical iPhone builds, use the same `XCODE_XCCONFIG_FILE` mechanism as
above.

```xcconfig
NEOANKI_STUDY_ANALYTICS_URL = https:/$()/neoanki-study-analytics.your-subdomain.workers.dev/v1/study-counts
```

In a configured build, the learner can turn on **Share study activity** in
iOS Settings or macOS Settings under **Integrations**. Keep the App Store
privacy answers current when publishing a build with collection available.
The app privacy manifests declare Device ID and Product Interaction for
analytics. See [Apple's App Privacy Details](https://developer.apple.com/app-store/app-privacy-details/).

Read aggregate counts with the report token loaded into
`NEOANKI_STUDY_REPORT_TOKEN` locally. Set `NEOANKI_STUDY_WORKER_URL` to the
Worker's base HTTPS address.

```bash
printf 'header = "Authorization: Bearer %s"\n' "$NEOANKI_STUDY_REPORT_TOKEN" |
  curl --fail-with-body --silent --show-error --config - \
    "${NEOANKI_STUDY_WORKER_URL}/v1/summary?days=30"
```

The report covers the requested 1 to 90 UTC days through today and returns
the number of installations with a reported review and their total reviews.
Today is partial. Offline activity may arrive later.

## Local data

Development and installed macOS builds normally share
`~/Library/Application Support/neoanki2/`. Never run two instances against the
same library, and back it up before testing migrations or unreleased builds.

**Next:** [Run tests and validation](../testing/)
