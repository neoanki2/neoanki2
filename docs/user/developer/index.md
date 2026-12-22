---
title: Developer guide
description: Set up NeoAnki2, understand its boundaries, run the supported checks, and change public contracts safely.
audience: developer
parent: User Guide
permalink: /user/developer/
---

# Developer guide

This is the canonical contributor path for NeoAnki2. End-user installation and
study instructions remain in the [user guide]({{ '/user/' | relative_url }});
the pages here cover source builds, tests, architecture, API work,
documentation, and releases.

## Start contributing

1. [Prepare a development checkout](setup/).
2. [Run the supported test and validation commands](testing/).
3. [Measure interaction latency against a library copy](performance-benchmarks/).
4. [Know the dictionary quirks Reading Mode meets in real books]({{ '/testing/dictionary-quirks/' | relative_url }}).
5. [Check Reading Mode analysis against the companion's JavaScript]({{ '/testing/reading-parity/' | relative_url }}).
6. Read the [architecture and dependency rules]({{ '/ARCHITECTURE/' | relative_url }}).

## Change a contract

- [Add or change a local API endpoint](api-development/).
- [Maintain generated and hand-written documentation](documentation/).
- [Work on the portable deck format]({{ '/reference/' | relative_url }}).
- [Build deck-builder add-ons]({{ '/ADDONS/' | relative_url }}).
- [Build offline vocabulary packs]({{ '/OFFLINE_VOCABULARY/' | relative_url }}).
- [Review the vocabulary API requirements]({{ '/VOCABULARY_API/' | relative_url }}).

## Prepare a release

- [macOS release procedure]({{ '/RELEASING/' | relative_url }})
- [Mac App Store release]({{ '/MAC_APP_STORE_RELEASE/' | relative_url }})
- [iOS and iPadOS release checklist]({{ '/IOS_RELEASE/' | relative_url }})
- [Local API acceptance evidence]({{ '/reference/local-api-acceptance/' | relative_url }})

## Understand decisions and history

- [Device-local study session recovery and ordered undo ADR]({{ '/adr/0006-device-local-study-session-recovery/' | relative_url }})
- [Shared native workflow and presentation boundary ADR]({{ '/adr/0005-shared-native-workflows/' | relative_url }})
- [Whole-library backup, restore, and iCloud sync ADR]({{ '/adr/0007-library-backup-and-restore/' | relative_url }})
- [Paced CloudKit bulk transfers and local transfer metrics ADR]({{ '/adr/0008-cloudkit-bulk-transfer-pacing/' | relative_url }})
- [Graded card schedules ahead of bulk sync ADR]({{ '/adr/0009-review-schedules-ahead-of-bulk-sync/' | relative_url }})
- [Apply staged sync changes without waiting for CloudKit ADR]({{ '/adr/0010-apply-staged-sync-changes-locally/' | relative_url }})
- [Item source provenance ADR]({{ '/adr/0011-item-source-provenance/' | relative_url }})
- [Reading analysis in the app ADR]({{ '/adr/0012-reading-analysis-in-the-app/' | relative_url }})
- [Video sentence mining ADR]({{ '/adr/0013-video-sentence-mining/' | relative_url }})
- [Shared content rendering and editing ADR]({{ '/adr/0014-shared-content-rendering-and-editing/' | relative_url }})
- [Courses on decks ADR]({{ '/adr/0015-courses-on-decks/' | relative_url }})

- [Whole-system architecture audit and source atlas (November 17, 2026)]({{ '/audits/architecture-2026-11-17/' | relative_url }})

- [Typed native creation and bounded study heads ADR]({{ '/adr/0004-typed-native-creation-and-study-heads/' | relative_url }})
- [Typed creation implementation and performance evidence]({{ '/audits/typed-native-creation-implementation-2026-11-16/' | relative_url }})

- [Fresh simplification and performance investigation]({{ '/audits/comprehensive-codebase-review-2026-11-16/' | relative_url }})

- [Product model]({{ '/PRODUCT/' | relative_url }})
- [Feature roadmap]({{ '/roadmap/' | relative_url }})
- [Design system]({{ '/DESIGN/' | relative_url }})
- [Shared application and UI layers ADR]({{ '/adr/0001-shared-application-and-ui-layers/' | relative_url }})
- [CloudKit offline-first sync ADR]({{ '/adr/0002-cloudkit-offline-first-sync/' | relative_url }})
- [Application library boundary ADR]({{ '/adr/0003-application-library-boundary/' | relative_url }})
- [Infinite Study RFC]({{ '/proposals/infinite-study/' | relative_url }})
- [Persistent spoken-response proposal]({{ '/proposals/persistent-spoken-responses/' | relative_url }})
- [Practice progression proposal]({{ '/proposals/practice-progression/' | relative_url }})
- [Practice progression UX proposal]({{ '/proposals/practice-progression-ux/' | relative_url }})
- [Personal vocabulary and immersion research]({{ '/proposals/personal-vocabulary-and-immersion/' | relative_url }})
- [YouTube sentence mining investigation and mitigation plan]({{ '/proposals/youtube-sentence-mining-investigation/' | relative_url }})
- [Legacy documentation-maintenance guide]({{ '/user/maintaining-documentation/' | relative_url }})

The repository-level `CONTRIBUTING.md`, `README.md`, and `AGENTS.md` are short
entry points. This guide is the maintained source of contributor instructions.

- [Native command/read coordination and maturity ADR]({{ '/adr/0002-native-library-commands-and-maturity/' | relative_url }})
- [Mobile due-count freshness and performance evidence]({{ '/audits/mobile-due-counts-2026-11-19/' | relative_url }})
- [Mac statistics navigation performance evidence]({{ '/audits/mac-statistics-navigation-2026-11-19/' | relative_url }})
