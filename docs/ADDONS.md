---
title: Deck builder addons
description: Extend NeoAnki with bundled or external deck builders without adding subject-specific behavior to Core.
audience: developer
parent: Developer Guide
---

# Deck builder addons

NeoAnki deck builders are app-level features that produce a validated
`PreparedGeneratedDeck`. They do not receive an `ItemStore` or write directly to
a library database, and they never write deck files.

## Boundaries

`NeoAnkiApplication` defines the host contract: builder metadata
(`DeckBuilderDescriptor`), the root decks offered to a builder
(`DeckBuilderHostContext`), the prepared `GeneratedDeckCreation`, and
`GeneratedDeckCreationController`, which prepares off the main actor and reuses
the pending creation when the same content targets the same parent. A bundled
builder depends on Application and describes its deck as a `GeneratedDeckDraft`:
a root deck title, text-field item types with their card setups, and text items
with tags. `NeoAnkiSharedUI` registers the builders included in a release in
`DeckBuilderRegistry.bundled`, which both the Mac and iPhone/iPad shells list.

The data flow is:

```text
builder input -> GeneratedDeckDraft -> GeneratedDeck.prepare -> native creation
```

`GeneratedDeck.prepare` validates the complete draft and enforces
`GeneratedDeckLimits` before anything is persisted. The host then creates the
root deck beneath the chosen deck in one transaction. A stable command identity
derived from the prepared content lets the host recover an uncertain result
without creating a duplicate.

This direction keeps Core domain-neutral:

```text
app shell -> NeoAnkiSharedUI registry -> bundled builder -> NeoAnkiApplication
          -> NeoAnkiCore generated-deck creation
```

`NeoAnkiCore` never depends on a builder.

## Distribution models

### Bundled builders

Bundled builders are package targets compiled into NeoAnki2 and registered in
`NeoAnkiSharedUI`. They provide an integrated experience on Apple platforms, but users cannot
install new native code after the app ships.

`PoemDeckBuilder` is the first bundled builder. The user selects an existing
root deck, and the host places the generated poem beneath it after import. The
builder stores the author as an `author:<name>` item tag and creates one Basic
card for each line after the first. Each prompt contains the preceding one or
two nonblank lines, extending backward when the same context occurs more than
once. Blank lines in that context preserve stanza separation.

`ProseDeckBuilder` creates ordered recall cards from a passage and keeps source
editing and generated cards together. These two builders are the bundled catalog.
On iPhone and iPad, choose **Create → Build Deck** to open the catalog.

The former vocabulary builder and generator have been removed. Their separate
paradigm editor duplicated vocabulary authoring and required unnecessary setup.
**Add Word** creates meaning-recall and Cloze pairs and offers dictionary-assisted
field filling through **Use Custom Item Type…**. Offline `.neovocab` package
storage, lookup, and sync remain independent of deck builders. Existing generated
vocabulary items remain ordinary library data and can still be studied and edited.

### External builders

A CLI, website, agent, or companion app can produce a portable `.neodeck` file
(see the [portable deck format]({{ '/PORTABLE_DECK_FORMAT/' | relative_url }})) or
add content through the [local HTTP API]({{ '/user/local-api/' | relative_url }}).
Users import a `.neodeck` file with **Import Deck…**. This is the preferred third-party
extension model because it works on macOS and iOS without loading third-party
code into NeoAnki2.

### Native extensions

macOS can support separately installed providers with ExtensionKit and a
versioned IPC contract. iOS does not currently allow a third-party app to host
native extensions supplied by another third-party app; custom extensions are
limited to code shipped with the containing app. NeoAnki therefore does not use
native extension loading as its cross-platform addon contract.

### Declarative or scripted addons

A future declarative recipe format could add downloadable behavior while keeping
the host in control of supported operations. General JavaScript or Wasm plugins
would require a separate capability model, resource limits, package integrity,
and App Review analysis. They are not part of the current builder contract.

## Adding a bundled builder

1. Add a package target outside `NeoAnkiCore`.
2. Build a `GeneratedDeckDraft` and prepare it with `GeneratedDeck.prepare`.
3. Prepare through `GeneratedDeckCreationController` and report the resulting
   `GeneratedDeckCreation` through the host callback.
4. Expose a stable `DeckBuilderDescriptor` and a SwiftUI form.
5. Add an `AnyDeckBuilderFeature` for it to `DeckBuilderRegistry.bundled`.
6. Test the prepared draft content, validation limits, creation, and schema reuse.

Builders must not embed credentials, load executable code, or bypass generated
deck limits.
