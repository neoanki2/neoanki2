---
title: "ADR 0014: Shared content rendering and editing"
description: Mac and iOS render item content and edit item fields with one set of SharedUI views; platform targets only compose them, and platform conditionals stay in small SharedUI helpers.
audience: developer
---

# ADR 0014: Shared content rendering and editing

- Status: Accepted
- Date: 2026-12-14
- Context: [ADR 0001]({{ '/adr/0001-shared-application-and-ui-layers/' | relative_url }}),
  [ADR 0005]({{ '/adr/0005-shared-native-workflows/' | relative_url }}),
  [Content and media]({{ '/user/content-and-media/' | relative_url }})

## Context

ADR 0005 shared study and authoring workflows between Mac and iOS but left
"platform-native layout, navigation and input adaptation" in each shell. In
practice that meant two copies of the code that draws and edits item content:

- `Sources/NeoAnki2` had its own `ContentValueView`, media views, image loader,
  and video player. `Sources/NeoAnkiIOS/StudySessionView.swift` had another set.
  Text sizes, blurred media, and missing-media states were decided twice.
- The Mac cloze editor (`Sources/NeoAnki2/ClozeFieldEditor.swift`) had group,
  hint, and remove controls. The iOS one (`Sources/NeoAnkiIOS/ClozeSelectionEditor.swift`)
  had only **Make Cloze** and **Clear Blanks**.
- The Mac Add Item form and the iOS field editor each switched over every
  field type.

Courses need a new content type, the Document, with headings, lists, tables,
callouts, examples, media, collapsible sections, and inline audio. Writing its
renderer and block editor twice, and keeping them identical, was not an option.

## Decision

1. **One layer for each concern.**
   - `NeoAnkiCore` holds the content model and its validation
     (`ContentValue`, `RichDocument`, `RichDocumentValidation`).
   - `NeoAnkiFeatures` holds `@Observable` models with the editing rules, for
     example `RichDocumentEditorModel` (block operations, undo and redo,
     validation) and `CourseFeatureModel`.
   - `NeoAnkiSharedUI` holds every view that renders or edits content.
   - The Mac and iOS targets compose those views into their windows, forms,
     and navigation. They add no content rendering or field editing of their own.
2. **Rendering is shared.** `ContentValueView`, `ResolvedMediaView`, and the
   shared `MediaImageLoader` replace the per-platform copies. Text size is a
   semantic `ContentTextStyle` that each platform resolves to its own font. Blurred media follows the shared visibility policy on both.
   `RichDocumentView` renders documents for study cards, item detail, and lessons.
3. **Editing is shared.** `FieldValueEditor` is the editor for one field of any
   type on both platforms. `ClozeFieldEditor` merges the two cloze editors:
   iOS gains the Mac's **Add to** group picker, per-blank group and hint
   controls, and remove buttons, and both platforms call the action
   **Mark Blank**. `RichDocumentEditor` edits Document fields. The hosting form
   still supplies its container, focus, labels, identifiers, and the
   platform's media picker, because file panels, Photos, and the camera are
   platform services.
4. **Native views live in an adapter module.** SharedUI stays SwiftUI-only,
   apart from its existing `RubyText` exception. The AppKit and UIKit pieces
   the shared views need sit in `NeoAnkiPlatformViews`, next to the native
   editors already in `NeoAnkiTextEditing`: `PlatformImage`,
   `MediaImageLoader`, and the animated image view; `PlatformVideoSurface`
   with the Mac's AppKit player view; and `ContentTextStyle` with its native
   font metrics and attributed strings for ruby layout. SharedUI keeps only
   small `#if os` layout choices, such as `ContentTextStyle.forStudyHole`.
   Feature models and Core contain no platform conditionals.

This extends ADR 0005: workflows were already shared; now the content views
inside them are too.

## Consequences

- A renderer or editor fix lands on both platforms at once, and the Mac and
  iOS cloze editors can no longer drift apart.
- The architecture rule in ADR 0001 that `NeoAnkiSharedUI` imports no AppKit
  or UIKit and wraps no platform views still holds, with `RubyText` as its
  only exception. A new native view or metric belongs in
  `NeoAnkiPlatformViews` (or `NeoAnkiTextEditing` for editors), not in SharedUI.
- Platform targets keep their navigation, window composition, menus,
  commands, file panels, and media capture. They lose their own content views.
- On iOS, the cloze editor's button is now **Mark Blank** instead of
  **Make Cloze**, and it offers groups, hints, and removing single blanks.
- Layout rules that need tests, such as table spans and list markers, live in
  `RichDocumentLayout` and are tested headlessly in `NeoAnkiSharedUITests`.

## Future improvements

- **Media pickers.** Adding images, audio, and video to a field still uses
  each platform's picker. Document media blocks cannot be added in the editor
  yet for the same reason.
- **Keyboard undo in documents.** The document editor keeps its own history
  behind its Undo and Redo buttons. It is not connected to the window's undo
  manager, so Command-Z does not undo block changes.
