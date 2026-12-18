---
version: 1
slug: "sources-neoanki2-macitemtypestudioview-swift"
primary_target: "Sources/NeoAnki2/MacItemTypeStudioView.swift"
related_targets: ["Sources/NeoAnkiIOS/ItemTypeStudioMobileView.swift","Sources/NeoAnkiSharedUI/CardSetupEditorView.swift","Sources/NeoAnkiSharedUI/ItemTypeStudioDataView.swift","Sources/NeoAnkiSharedUI/ItemTypeStudioReviewView.swift"]
---

# Surface brief: Item Type Studio

Visitor mode: **Operate**. An author configures a type and checks how its
data becomes study cards. The card is the editing surface. Selections reveal
only actions for that content, in a strip beneath the card.

- **Fields** shows single values and repeatable fields together, with shared
  rows identified by ownership. A source link opens its field or list column.
- Each Card setup has **Compose**, **Response**, and **Generation**. Compose
  renders the sample through the study renderer. Order includes content not
  visible in the selected sample. Preview removes editing controls.
- Focus follows authored order. Spatial layouts keep named placements.
  Dragging and the Move actions preserve the content's reveal and purpose.
- Keep Fields and setup navigation beside the workspace on wide screens.
  Compact navigation opens a destination while preserving the type draft.
- Review & Save uses the backend's prepared impact, including affected decks,
  kept and retired cards, row values, and recordings. Stale impact requires
  a fresh review. Validation returns to the affected destination.
- Use native semantic colors, keyboard navigation, Dynamic Type, VoiceOver,
  and Reduce Motion. Keep the card stable as content selection changes.
