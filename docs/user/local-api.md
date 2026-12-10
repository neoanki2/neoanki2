---
title: Local automation API
description: Enable the loopback API, approve least-privilege clients, manage access, and diagnose connections safely.
audience: user
nav_order: 10
parent: User Guide
---

# Local automation API

NeoAnki's versioned API lets a program on the same Mac automate authoring,
study, media, and deck transfers. It is local automation only: it is not a
synchronization service, a remote-access server, or an AnkiConnect
compatibility endpoint.

The API is disabled on a clean installation. It listens only on IPv4 loopback
(`127.0.0.1`) after a user explicitly enables it. Do not use a proxy, tunnel,
port-forward, or firewall exception to expose it to another device.

## Enable or disable the API

1. Open **NeoAnki → Settings** and select **Local API**.
2. Turn on **Enable local automation API**.
3. Confirm that the status says **Listening on the configured loopback port**.

The default address is `http://127.0.0.1:8766`. Turning the setting off closes
the listener and active event streams immediately; it does not alter library
content or approved-client records.

For a liveness check that exposes no library information, request:

```sh
curl --fail --silent http://127.0.0.1:8766/health
```

A successful response is exactly `{"status":"ok"}`.

## Change the port

In **NeoAnki → Settings → Local API**, enter a port from `1024` through `65535`
and choose **Apply**. If the API was running, NeoAnki closes the previous
listener before trying the new port.

When another process already owns the selected port, NeoAnki doesn't listen
and reports that exact port conflict. It never scans for or silently chooses
another port. The API stays enabled and NeoAnki keeps trying the same port: it
starts listening as soon as the port is free, including after an update or
restart, when the previous copy of NeoAnki may still be releasing it. To use a
different port instead, enter it and choose **Apply**. Only turning off
**Enable local automation API** turns the API off.

## Approve a client

A new client sends a pairing request containing its display name, requested
scopes, and—only for a browser client—its exact origin. NeoAnki displays all of
these values in **Approve Local API Client?**. Check them before choosing
**Approve**. Choose **Deny** if the request is unexpected or asks for broader
access than its purpose requires.

Approval returns an opaque bearer token to that client once. NeoAnki does not
show the token later. A pairing request expires after five minutes, and NeoAnki
shows at most one approval prompt at a time.

NeoAnki stores only a one-way verifier for each token in its private application
support directory. It does not store bearer tokens or request macOS Keychain
access. After updating from an older build that used Keychain storage, pair each
client again; NeoAnki intentionally does not read the legacy entry so the update
cannot trigger a Keychain permission prompt.

Scopes are independent permissions:

| Scope | Allows |
| --- | --- |
| `library.read` | Read decks, item types, items, cards, media, and changes |
| `items.write` | Create, replace, delete, and tag items |
| `decks.write` | Create, update, and delete decks through guarded plans |
| `schemas.write` | Create and reconcile item types and persisted templates (shown as Card setups) |
| `study.review` | Create study sessions, reserve cards, review, revert, suspend, and reset |
| `study.responses.read` | List persistent spoken responses and download their audio |
| `study.responses.delete` | Permanently delete persistent spoken responses |
| `media.write` | Upload and reserve validated media bytes |
| `library.import` | Stage, validate, and commit imports |
| `library.export` | Create and download portable-deck exports |
| `vocabulary.read` | List installed vocabulary packs and read entries and declared media |
| `vocabulary.write` | Stage, validate, install, and remove vocabulary packs |

`settings.write` and `ui.control` are reserved and provide no version-1
operations. Use the smallest set of scopes that completes the integration's
job. A read-only tool normally needs only `library.read`. Existing approvals do
not gain either study-response scope automatically.

Image Occlusion items use a typed content value containing their media
reference, occlusion mode, and mask groups. Each mask carries its own ID, group,
rectangle, and optional answer text. The API validates these fields and rejects
unknown members; correct malformed content using the field-specific validation
errors returned by the item endpoints.

## Retrieve saved spoken responses

An explicitly approved client can list `/v1/study-responses`, filter by card,
item, tag, or submission time, and follow its signed cursor. Metadata and exact
validated bytes are available at `/v1/study-responses/{id}` and its `/content`
endpoint. Verify the returned SHA-256 digest before processing the recording.

Personal response audio is intentionally absent from generic media routes and
ordinary `library.read` changes. Deletion requires `study.responses.delete`,
the response `ETag`, and an idempotency key. It never unsuspends the completed
card. Treat downloaded recordings as sensitive personal data.

## Use installed vocabulary packs

A vocabulary client can discover installed packs with
`GET /v1/vocabulary-packs`, search a selected pack with
`GET /v1/vocabulary-packs/{id}/entries`, retrieve a complete entry by ID, and
download media declared by that pack. These operations are fully offline and
require `vocabulary.read`; they neither create NeoAnki items nor grant access to
the rest of the library.

The API fully validates a pack before its first lookup. Later lookups reuse the
same read-only validated pack while its complete filesystem signature remains
unchanged; any detected change forces full validation again. There is no
network fallback when an installed pack is missing or invalid.

To turn a vocabulary result into a study item, request `items.write` separately
and submit the selected lexical fields through the item endpoints. To install
or remove whole immutable `.neovocab` packs, use `vocabulary.write` and the
staged `/v1/vocabulary-pack-imports` lifecycle. The API accepts declared bytes,
not local paths or remote URLs. An individual staged vocabulary file and its
complete declared pack may each be up to 4 GB. The loopback HTTP listener does
not impose a smaller default request ceiling. See the
[normative vocabulary API contract]({{ '/VOCABULARY_API/' | relative_url }}) for routes, limits,
preconditions, and job states.

## Use and protect a token

Protected requests use `Authorization: Bearer <token>`. Never put a token in a
URL, query parameter, source file, screenshot, issue report, analytics event,
or command pasted into a shared shell history. Prefer an operating-system
credential store. For short local diagnostics, read it from a protected
environment variable without printing it:

```sh
curl --fail --silent \
  -H "Authorization: Bearer ${NEOANKI_API_TOKEN:?token is not set}" \
  http://127.0.0.1:8766/v1/clients/current
```

The [generated API reference]({{ '/api/' | relative_url }}) documents every
endpoint, parameter, scope, response, and shared error. Its downloadable
OpenAPI document is byte-for-byte identical to `GET /v1/openapi.json` from the
app. Mutating clients must follow its `If-Match` and `Idempotency-Key`
requirements; retrying a write without those controls can produce a revision
conflict or be rejected.

## Inspect or revoke access

Approved clients appear in **NeoAnki → Settings → Local API → Approved
clients**. Each entry shows the display name and exact scopes. Choose **Revoke**
to invalidate that client's token. Revocation affects its next request and
closes an already-open event stream.

An authenticated client can inspect or revoke only itself with
`GET /v1/clients/current` and `DELETE /v1/clients/current`. Self-revocation
requires the current `ETag` in `If-Match`.

## Diagnose connection and request errors

| Symptom | Check |
| --- | --- |
| Connection refused | Confirm **Enable local automation API** is on, the status says **Listening**, and the client uses the displayed port. |
| Port unavailable | Stop the process using that port or apply another port; NeoAnki will not choose one automatically. |
| `401 unauthorized` | The bearer token is absent, malformed, expired, or revoked. Pair again if the grant was revoked. |
| `403 insufficient_scope` | Inspect the client's approved scopes and pair a separate least-privilege client if more access is genuinely required. |
| `403 invalid_host` or origin error | Use the displayed `127.0.0.1:<port>` authority. Browser clients must use the exact origin approved during pairing. |
| `412 revision_conflict` | Fetch the resource again, review the new state, and retry with its new `ETag`. |
| `428 precondition_required` | Supply the documented `If-Match` header. |
| `409 idempotency_conflict` | Do not reuse an `Idempotency-Key` for different input. Allocate a new key for a new logical operation. |
| `422 validation_failed` | Read the machine-readable `errors` pointers and correct the request; unknown members are rejected. |
| `413 payload_too_large` | Reduce the JSON, media, or staged transfer below the endpoint's documented limit. |

Errors use `application/problem+json` and include a stable `code` plus a
`requestId`. Record the request ID, app version, route, status, and approximate
time when diagnosing a problem. Do not record the authorization header or
request content that contains private study material.

## Report a security issue

Use the repository's [private vulnerability reporting
form](https://github.com/neoanki2/neoanki2/security/advisories/new) for a
suspected token, authorization, loopback, path, media, or data-disclosure flaw.
Include the NeoAnki version, macOS version, affected route, response status and
`requestId`, and minimal reproduction steps.

Never include a live bearer token, full `Authorization` header, private item or
answer content, imported deck, media bytes, local API authorization file, or
library database. Revoke the affected client before collecting diagnostics. If
a token must be represented, use a fixed placeholder such as
`<redacted-token>`.

---

**References:** [Generated endpoint reference]({{ '/api/' | relative_url }}) ·
[Internal design requirements]({{ '/LOCAL_API/' | relative_url }})
