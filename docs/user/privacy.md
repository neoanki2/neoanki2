---
title: Privacy policy
description: How NeoAnki2 handles your study content, permissions, and optional private iCloud sync.
audience: user
parent: User Guide
nav_order: 42
permalink: /user/privacy/
---

# Privacy policy

Effective December 16, 2026. NeoAnki2 is provided by Oleksii Grachov.

## Your study data

NeoAnki2 stores your study library, review history, saved responses, and media
on your device. You can use the app offline without a NeoAnki2 account.
The app does not include advertising, analytics, or tracking SDKs.

## Optional study analytics

In builds that offer Study Analytics, **Share study activity** is off until you
enable it in Settings. NeoAnki2 then sends daily counts of graded card reviews
and a random installation ID to a NeoAnki2 service hosted by Cloudflare. The
counts cover grades made in the app after you enable sharing. They include
repeated reviews and exclude changes to an already recorded grade. The ID
lets the service count an installation once per reporting period. Reports use
UTC dates and show aggregate totals.

The report contains only the installation ID, date, and count. It excludes
account information, card and deck identifiers, study content, answers, and
media. Cloudflare processes network connection information to limit requests.
NeoAnki2 keeps the submitted daily counts and installation IDs for 90 days.

Turning sharing off stops future collection and discards any counts waiting to
be sent. Counts already received expire on the same 90-day schedule. Enabling
sharing again creates a fresh installation ID.

## Optional iCloud sync

iCloud sync is off until you enable it. Before library content first uploads,
the app creates a local library backup. When enabled, library content and associated media synchronize
through your private CloudKit database in your Apple iCloud account. Saved
spoken responses and their private recording files stay on the device and are
not uploaded through this sync feature. The developer does not have access to
your private database. Apple provides this
service under its [privacy policy](https://www.apple.com/legal/privacy/).

The same optional iCloud setting also enables vocabulary-pack synchronization.
Installed dictionary packages upload automatically to your private iCloud
database. Other devices fetch the catalog of available packs; a dictionary's
files download only when you choose Download. Downloaded packs remain available
offline. No dictionaries are shared publicly or sent to a developer-operated
server.
Removing a pack from one device keeps its iCloud copy and cards already created
from that pack. **Delete from iCloud** in Vocabulary Packs deletes an uploaded
pack version from your private iCloud database for all your devices. It keeps
cards created from it, and devices that already downloaded it keep their
offline copy without uploading it again.

Disabling sync stops future synchronization on that device. It does not delete
copies already stored in iCloud or on your other devices. Manage those copies
through your Apple account and device settings. Export a backup before deleting
any app data.

## Ready-made vocabulary packs

**Download Packs** in Vocabulary Packs lists free packs published on GitHub.
Only when you open it does the app request the pack list from
`raw.githubusercontent.com`, and only when you choose **Download** or
**Update** does it request that pack's files from `github.com`, which
redirects to GitHub's file storage (`objects.githubusercontent.com` or
`release-assets.githubusercontent.com`). These are ordinary HTTPS requests,
without cookies, sign-in, or any identifier or library content, processed by
GitHub under its own [privacy statement](https://docs.github.com/site-policy/privacy-policies/github-general-privacy-statement).
They reveal your IP address and which packs you download, as any download
does. Downloaded packs work offline; nothing is uploaded except, with iCloud
sync on, to your private iCloud like any installed pack. The app checks the
free storage space first so a download cannot fill the device.

## Optional online example generation

Cloudflare Workers AI is off by default. In builds that offer it, you can
enable it in Settings. When you choose **Generate Example**, NeoAnki sends the
target word or phrase, its meaning, and the language to a NeoAnki endpoint
hosted by Cloudflare. The endpoint sends those details to Workers AI to
generate a sentence. A correction request can also include model-generated
sentences to avoid repeating. Requests exclude account identifiers, review
history, and media. Cloudflare uses connection information to limit requests, and
the endpoint keeps a daily request count. NeoAnki's endpoint does not store or
log the supplied text or generated sentences. See [Cloudflare's Workers AI data
policy](https://developers.cloudflare.com/workers-ai/platform/data-usage/) for
its processing and retention practices.

## Camera, microphone, photos, and notifications

Camera, microphone, and photo access let you add media to study items or record
answers. Media attached to study items remains in your library and is included
in private iCloud sync when you enable it. Temporary comparison recordings are
removed when the card changes or the study session closes. Saved spoken
responses remain on the device and are excluded from private iCloud sync.
On iPhone and iPad, the app may request permission to show a due-card badge when
your library first has due cards. It requests alert and sound permission when you
enable study reminders. Both permissions are optional; you can continue studying
without them.
Due Cards widgets use shared on-device storage to show aggregate due
information. You can revoke permissions in device Settings.

## Imports, exports, and support

Files you import become part of your local library. Exported files can contain
study content and media; you decide where to save or share them. Links to the
documentation and support website open external web pages, whose hosts may
process ordinary web requests under their own policies.

If you contact support by email or through GitHub, the information you choose
to send is used to respond to your request. Do not attach private libraries or
media to public issues. See [support](../support/) for reporting guidance.

## Retention and changes

Your study data remains on your devices and, if enabled, in your private iCloud
database until you remove it. Uninstalling the app does not necessarily remove
iCloud copies, exported files, or backups. This policy will be updated if the
app's data practices change.

Contact [grachov.alexey@gmail.com](mailto:grachov.alexey@gmail.com) with privacy
questions.
