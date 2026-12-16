---
name: NeoAnki2
title: Design system
parent: Developer Guide
description: Calm native study surfaces for Mac, iPhone, and iPad, with readable content and focused controls.
audience: developer
colors:
  accent-study: "{system.controlAccentColor}"
  surface-sidebar: "{system.controlBackgroundColor}"
  surface-detail: "{system.windowBackgroundColor}"
  text-primary: "{system.labelColor}"
  text-secondary: "{system.secondaryLabelColor}"
  text-tertiary: "{system.tertiaryLabelColor}"
  semantic-error: "{system.systemRed}"
  semantic-success: "{system.systemGreen}"
typography:
  card-prompt:
    fontFamily: "SF Pro, system-ui"
    fontSize: "34pt"
    fontWeight: 400
    lineHeight: 1.25
  card-answer:
    fontFamily: "SF Pro, system-ui"
    fontSize: "28pt"
    fontWeight: 400
    lineHeight: 1.3
  ui-title:
    fontFamily: "SF Pro, system-ui"
    fontSize: "22pt"
    fontWeight: 600
    lineHeight: 1.2
  ui-body:
    fontFamily: "SF Pro, system-ui"
    fontSize: "17pt"
    fontWeight: 400
    lineHeight: 1.45
  ui-caption:
    fontFamily: "SF Pro, system-ui"
    fontSize: "15pt"
    fontWeight: 400
    lineHeight: 1.3
rounded:
  sm: "6pt"
  md: "8pt"
  lg: "10pt"
spacing:
  xs: "8pt"
  sm: "12pt"
  md: "16pt"
  lg: "24pt"
  xl: "32pt"
  study-column-max: "600pt"
components:
  button-primary:
    backgroundColor: "{colors.accent-study}"
    textColor: "#FFFFFF"
    rounded: "{rounded.md}"
    padding: "8pt 16pt"
  button-secondary:
    backgroundColor: "transparent"
    textColor: "{colors.text-primary}"
    rounded: "{rounded.md}"
    padding: "6pt 12pt"
  grade-button:
    backgroundColor: "transparent"
    textColor: "{colors.text-primary}"
    rounded: "{rounded.sm}"
    padding: "6pt 14pt"
---

# Design System: NeoAnki2

<!-- SEED+SCAN: Visual strategy established from product research and incumbent SwiftUI; re-run $impeccable document after major UI passes to refresh extracted tokens. -->

> **Note:** Domain architecture and learning-science rationale live in [`ARCHITECTURE.md`]({{ '/ARCHITECTURE/' | relative_url }}). This file is the **visual design system** for the SwiftUI shell.

## Overview

**Creative North Star: "The Quiet Desk"**

NeoAnki2 should feel like a well-lit desk: one open page (the card), a tidy stack of notes to the side (the item list), and almost nothing else competing for attention. The product is a **calm study tool for Mac, iPhone, and iPad**.

Research across native SRS apps (immemor, sumi, SpaceRep, Cortex) and Apple platform guidance (HIG, WWDC25 design system) converges on one strategy: **platform-native restraint + content-forward layout**. Competitors that win on trust use minimal chrome, FSRS without spectacle, and typography that privileges the card. Anki’s spreadsheet density and Quizlet’s game visuals are explicit anti-references.

NeoAnki2 expresses brand through **precision and calm** — correct split-view structure, keyboard-first study, semantic system colors, and a single accent reserved for primary forward motion (Study, Show Answer). Scheduling stays invisible; the card is the only hero per screen.

**Key Characteristics:**

- Content-first: the selected Focus, Split, Media Aside, Media Hero, or Action
  Stage composition dominates the detail pane
- The active Mac Study Stage fits images proportionally into the available space;
  long text scrolls inline at its natural type size. Its response controls and
  action/grading footer stay fixed.
- Presets own responsive geometry. Authored data selects named regions and
  semantic purposes but never supplies arbitrary layout or markup.
- Mac-native: `NavigationSplitView`, menus, keyboard shortcuts, tooltips
- Semantically colored: SwiftUI system colors, not hard-coded grays
- Restrained accent: tint appears on ≤2 primary actions per screen
- Tonal depth: sidebar vs detail via system surfaces, not custom shadows
- No gamification visuals: no streak flames, progress rings, or confetti

## Colors

The palette is **semantic-first**. Prefer SwiftUI `Color` roles and `NSColor` system names so Light/Dark Mode, the user's chosen accent, and Increased Contrast adapt automatically.

### Primary

- **System Accent** (`controlAccentColor`): The app tint and primary action fill (Study, Show Answer). It follows the user's macOS accent and includes system-provided Light, Dark, and Increased Contrast variants. Apply via `.tint()` at app root; never as a full-bleed background.

### Neutral

- **Sidebar Surface** (`controlBackgroundColor`): Item list column; slightly recessed from detail.
- **Detail Surface** (`windowBackgroundColor`): Study and item preview — the “desk page.”
- **Primary Text** (`labelColor`): Card content, titles, button labels.
- **Secondary Text** (`secondaryLabelColor`): Subtitles, progress (“8 cards remaining”), metadata.
- **Tertiary Text** (`tertiaryLabelColor`): Hints, optional field labels, helper copy.
- **Separator** (`separatorColor`): Dividers between prompt and answer, header/footer rules.

### Semantic

- **Error Rose** (`systemRed` at ~12% opacity for banners; full red for icon): Inline errors only — always paired with icon + text.
- **Success** (`systemGreen`): Correct-answer feedback, paired with readable text and an icon.

### Named Rules

**The One Accent Rule.** The system accent appears only on primary forward actions (Study, Show Answer, Done on completion, and an empty state's single call to action). Grade buttons, list rows, browse chrome, and toolbars stay neutral bordered styles.

**The No Gamification Palette Rule.** Do not introduce streak orange, achievement gold, or chart rainbow colors. Progress is text (“8 cards remaining”), not rings or bars. The count includes each unresolved card once, so grading Again keeps it stable instead of moving a denominator.

## Typography

**Display Font:** SF Pro (system) — card prompt only  
**Body Font:** SF Pro (system) — all UI chrome, answers, forms  
**Label Font:** SF Pro (system) — captions, progress, toolbar

**Character:** Single-family, Apple-native, optimized for screen reading at desk distance. No display/body pairing — product UI clarity over editorial personality.

### Hierarchy

- **Card Prompt** (regular, `.largeTitle` / ~34pt, 1.25 line-height): Primary retrieval question; center-aligned in study column; multiline supported.
- **Card Answer** (regular, `.title` / ~28pt, 1.3 line-height): Revealed content; visually subordinate to prompt but still comfortable to read.
- **Display** (bold, `.title2`): The one number a pane exists to deliver — today, the scope home's due headline. Bold, not larger, because size above this belongs to the card. Whatever sits near it must be quieter than a section heading, or the weight stops reading as hierarchy.
- **Title** (semibold, `.title2` / `.title3`): Pane headlines and section headings.
- **Sidebar Row / Meta** (`.body` beside `.caption`): A compact, single-line
  navigation row. Name leads; actionable status such as “7 due” trails.
- **Body** (regular, `.body` / ~17pt): Form labels, descriptions, empty-state copy. Max ~65 characters per line in study column.
- **Caption** (regular, `.subheadline` / ~15pt): Progress, card counts, metadata, error banners.

### Named Rules

**The Card Type Scale Rule.** Only card prompt uses `.largeTitle`; only card answer uses `.title`. UI chrome never borrows card sizes — prevents “everything shouts.” Chrome that must lead a pane reaches for `uiDisplay`'s weight and the space around it, and demotes its neighbors, rather than asking for an exception to this rule.

**The Dynamic Type Rule.** Use semantic SwiftUI text styles via `DesignSystem.Typography` — never hard-coded `.font(.system(size:))` in production views.

## Layout

**Spatial model:** `NavigationSplitView` — sidebar (library destinations and deck scopes) + detail (scope home, study, browse, recordings, or item). This matches Mac user expectations (Reminders, Notes) and the confirmed study-flow brief.

The sidebar has one selection model and two clear groups. **Library** contains All Decks and Recordings; **Decks** contains the deck tree and Unassigned. Recordings is a first-class destination rather than a button floating above the selected scope, so the highlight always agrees with the detail pane. Deck rows navigate scopes, not items. The detail pane defaults to a **scope home** that answers "is there anything to study right now, and can I start" — not an enumeration of the library. Enumerating items is **browse mode**, a deliberate destination reached from the scope home link, the Library menu, or ⌥⌘B, and left with Escape.

| Region | Width | Behavior |
|--------|-------|----------|
| Sidebar | 220–340pt (ideal 260) | Deck scopes, selection, due counts |
| Detail | Flexible | Scope home (default), study session, browse mode, or item |
| Study reading column | max 600pt centered | Card content; never full-bleed text on ultrawide windows |
| Scope home column | max 600pt | Summary prose obeys the reading measure |
| Browse table | Full detail width | Dense state columns; the reading measure governs card text, not tables |
| Window default | 960×640pt | Comfortable split at launch |

**Spacing rhythm (8pt grid):** 8 / 12 / 16 / 24 / 32pt — padding in study header (12×20), card area (24×32), and footer actions (20pt horizontal, 16pt above and below, so the controls are vertically centered in the footer panel). On iPhone and iPad the footer is compact, like a toolbar: 16pt horizontal padding and a panel 12pt taller than its controls on each side inside the safe area. Its material extends through the home-indicator strip to the screen edge, and the controls move down by half of that strip, so the gap above them equals the gap below them to the screen edge (29pt each on an iPhone with a 34pt strip) without making the panel taller. The strip comes from the window's geometry, which excludes the keyboard: with a docked keyboard (or a hardware keyboard's shortcut bar) beneath the footer, or without a bottom safe area, the padding is an even 12pt above and below. Resizable Mac windows remain within the current screen's visible frame with 16pt clearance below the window, keeping the fixed footer clear of the display edge. Full Screen uses the complete screen without that clearance. AppKit owns window geometry during entry and exit; ordinary bounds resume after exit without a stored maximum-height cap.

**Study pane structure (top → bottom):**

1. Session header — progress + transient grade/Undo feedback + visible End Session control
2. Adaptive card stage — prompt, divider, answer; images fit the viewport and long text scrolls inline
3. Optional error banner — full width, subtle fill  
4. Fixed footer — Show Answer or grade row  

**Responsive behavior:** On iPhone, use independent destination stacks; iPad uses a sidebar. See the mobile design contract below.

### Named Rules

**The Split-First Rule.** Study never returns to a sheet modal on Mac. Detail pane owns the session.

**The Reading Measure Rule.** Card text lives in a centered column capped at 600pt (~65ch for typical content). Wide windows add margin, not longer line lengths. The cap governs prose and card content; dense tables in browse mode take the full detail width.

**The Study-Forward Default Rule.** The detail pane's default branch answers what to do now. A bare list of everything is never the landing state for a scope.

**The No Answers by Default Rule.** No library surface reveals an item's answer without an explicit request. Browse mode ships the Answer column hidden; row subtitles never carry it. Encountering an answer before being asked the question is a spoiled review, and the app's whole value is the asking. A considered default still owes the user a way out: the reveal lives in the menu bar with a shortcut, not only behind a header context menu, and the choice persists — otherwise the rule reads as a restriction nobody can lift.

## Elevation & Depth

**Philosophy:** Tonal layering, not drop shadows. Depth comes from system background roles and dividers — appropriate for a productivity surface and aligned with Apple’s content-forward direction (including Liquid Glass on **navigation only**).

- Sidebar uses `controlBackgroundColor` (recessed)
- Detail uses `windowBackgroundColor` (primary work surface)
- Dividers use `separatorColor` — 1pt horizontal rules only
- No card-style boxed containers around study content (no “floating card” shadow)

**Liquid Glass (macOS 26+):** Apply to sidebar chrome and toolbar if/when adopting Tahoe SDK. **Never** apply glass materials to the study prompt/answer area or item list rows — content stays opaque for readability (WWDC25: “navigation layer only”).

### Named Rules

**The Flat Study Stage Rule.** The study card is not a `Card` component with shadow. It is text on the desk — divider + typography hierarchy only.

## Shapes

- **Corner radius:** System default for buttons (`.bordered`, `.borderedProminent`) — do not custom-radius primary controls.
- **Forms:** `.formStyle(.grouped)` for Add Item sheet — Mac settings pattern.
- **Popovers:** Grade help uses standard popover; no custom corner treatment.
- **Icons:** SF Symbols only — `play.fill`, `plus`, `questionmark.circle`, `checkmark.circle`, `rectangle.stack`.

### Named Rules

**The Platform Shape Rule.** If SwiftUI or AppKit provides the control, use its default geometry. Custom radii only for future media containers (image/audio cards).

## Components

### Buttons

- **Shape:** System bordered styles (6–8pt effective radius)
- **Primary:** `.borderedProminent` — Study, Show Answer, Done on completion, and
  the single call to action in an empty state; uses accent tint
- **Secondary:** `.bordered` — grade buttons (Again/Hard/Good/Easy), Cancel, Skip Card
- **Tertiary:** `.borderless` — inline Undo and dismiss controls in the session header
- **Hover / Focus:** System-default; ensure keyboard focus ring visible
- **Disabled:** System dimmed state during `isGrading`

### Grade row

- **Layout:** Horizontal `HStack`, 12pt spacing, centered in footer
- **Labels:** Single word only (Again/Hard/Good/Easy) — meaning in tooltip + Help popover
- **Keyboard:** 1–4 shortcuts; VoiceOver labels include full meaning

### Study header

- **Feedback:** The latest grade, Undo, and dismiss control stay inline with progress instead of consuming a banner above the primary action.
- **Actions:** End Session is a visible, neutral borderless button and ends immediately. A standard borderless More menu groups Edit Card and Grade Help with SF Symbols and accessibility labels.
- **Hierarchy:** Progress leads, transient feedback follows, and secondary commands remain quiet so the fixed footer is the only primary-action region.

### Lists (sidebar)

- **Style:** Standard `List` with selection
- **Row content:** SF Symbol + body-weight title + compact trailing status; full
  inventory detail stays in the detail pane and accessibility label
- **Selection:** Exactly one highlighted destination, including Recordings
- **No** custom row backgrounds, swipe chrome, or trailing button clusters in v1

### Item type navigator

- **Editable definitions:** Lead the list without a redundant section label;
  use compact title + schema metadata rows.
- **Deck-provided definitions:** Group under **From Decks**, then disclose each
  source deck independently. Never present all imported definitions as one
  selectable “Included with Decks” object.
- **Read-only state:** Pair the section context with a lock glyph, an explicit
  accessibility value, and “From [deck] · Read-only” in the detail pane.
- **Adoption:** Offer one primary **Unlock for Editing…** action. Confirm with
  concrete existing-item and deck counts before moving the same definition into
  the editable list; retain duplication as the secondary isolation path.

### Preview-first Item Type Studio

- **Focused workspace:** While a draft is open, Studio replaces the Item Types
  navigator and its outer Done action. Save or Cancel restores the previous
  navigator selection.
- **Task order:** One compact, independently scrolling rail contains item-type
  name, Card setups, then Fields. The card canvas occupies the remaining height
  and is visible without scrolling at the 960×640pt default window size.
- **Canvas as editor:** Selecting content on the card adds a 2pt accent outline,
  a checkmark, and the selected accessibility trait. Its source, reveal,
  playback, placement, local order, duplicate, and remove controls live in one
  contextual inspector; empty holes remain direct Add targets.
- **Canvas controls:** Add content, Layout, and Show/Hide Answer stay beside the
  canvas. They never move below it in a long form.
- **Adaptive inspector:** At compact Mac widths, keep the rail and card visible
  and open setup, selected-content, and Advanced controls from a labeled
  **Inspector** sheet. At wide widths the same inspector becomes a fixed trailing
  pane. iPhone and iPad use the shared preview-first mobile overview with focused editing routes.
- **Traversal and motion:** Keyboard and VoiceOver order follows rail → canvas →
  inspector. Interactive targets are at least 44pt, validation mounts the
  necessary inspector context before focusing it, and answer concealment honors
  Reduce Motion.

### Empty states

- **Component:** `ContentUnavailableView` + SF Symbol + one primary action
- **Tone:** Direct, no exclamation-mark hype, no motivational filler
- **Content:** A short title and the action. Add at most one short line, and
  only when it says something the title and button do not (for example, what
  Unassigned collects). Screen space on Home and scope homes goes to counts,
  next-due times, and actions, not to captions restating them
- **Action size:** `.borderedProminent` at `.controlSize(.large)` — an empty
  surface has exactly one thing worth doing, so it is not a small button
- **Iconography:** Each state that can be reached in sequence carries a distinct
  symbol; "nothing due yet" and "session complete" must not look identical

### Sheets

- **Add Item on Mac:** Grouped form, min 420×220; Cancel/Save in toolbar
- **Use sparingly:** Prefer detail-pane inline editing when add-item becomes frequent

### Navigation

- **Split view:** Sidebar title “Items”; window title “NeoAnki2”
- **Toolbar:** Study (with due badge), Add Item — no icon-only mystery meat
- **Menus:** The app-level Study menu exposes keyboard commands; the in-session More menu holds Edit Card and Grade Help, while End Session remains visible beside it

### Signature element: Study reading column

The centered prompt → divider → answer stack is the product’s visual signature. Protect its simplicity: no badges, no side panels, no stats during review.

### Media fields

- **Layout:** Max width `study-column-max` (600pt); centered in the reading column like text cards.
- **Image / GIF:** Rounded 8pt container; optional alt text shown as caption (`ui-caption`, secondary color).
- **Audio / video:** Native AVKit controls; no custom chrome beyond system player.
- **Prompt behavior:** Respect `MediaBehavior` — autoplay only when slot requests it; honor Reduce Motion by skipping autoplay when the system setting is on.
- **Blur / hidden:** Image prompt slots may use blurred or hidden-until-answer presentation; answer side shows full media.

## Do's and Don'ts

### Do:

- **Do** use semantic SwiftUI colors (`.primary`, `.secondary`, `.tertiary`, `.red` for errors with icons).
- **Do** keep one primary action visible per study phase (Show Answer *or* grade row, never both prominent).
- **Do** expose keyboard paths (Space/Return, 1–4, ⌘⇧S) and document them in Grade Help.
- **Do** test Light, Dark, and Increased Contrast before shipping UI changes.
- **Do** adopt Liquid Glass on sidebar/toolbar when targeting macOS 26 — with opaque study content.

### Don't:

- **Don't** gamify: streaks, XP, leaderboards, celebratory animations, or progress rings.
- **Don't** use hard-coded `#888` grays — they break Dark Mode.
- **Don't** put custom shadows, gradients, or glass on card content.
- **Don't** use display serifs, condensed fonts, or “flashcard app cute” illustration styles.
- **Don't** copy Anki’s dense toolbar/grid aesthetic or Quizlet’s bright game UI.
- **Don't** show scheduling statistics during active review — study is for retrieval, not analytics. The scope home is the sanctioned place for due counts, the new/learning/review breakdown, and the next due time, because it is read *before* a session, not during one. Rendering the same numbers on the study stage remains prohibited.
- **Don't** reveal an answer anywhere in the library without being asked — see The No Answers by Default Rule.

## Research Summary (strategy rationale)

| Reference | Relevant lesson for NeoAnki2 |
|-----------|------------------------------|
| **Apple HIG / WWDC25** | Split view, content-forward layout; Liquid Glass on navigation only |
| **Reminders / Notes** | Structural reference for sidebar + detail on Mac |
| **immemor, sumi, Cortex** | “Quiet flashcard app” positioning — FSRS without spectacle |
| **Anki** | Anti-reference — density, legacy chrome, HTML-card aesthetic |
| **Quizlet** | Anti-reference — gamification, streaks, bright casual UI |
| **Incumbent code** | 600pt column, semantic fonts, bordered buttons, 8pt spacing grid |

**Recommended evolution path:**

1. **Now (macOS 14+):** Semantic system theme + Study Indigo tint + split layout (current direction)
2. **Study interactions (current):** Reveal, Cloze, Type, Choose, Arrange, Record, and Audio Submission use the shared study workflow and platform-specific controls
3. **macOS 26:** Liquid Glass sidebar/toolbar adoption without touching study stage opacity
4. **iPhone/iPad (current):** Independent navigation stacks, an iPad sidebar, and a keyboard-safe study footer; preserve typography through Dynamic Type


## iPhone and iPad design contract

The mobile surface follows calm native iOS, with Things and Apple Books as craft references.
Readable content, deliberate spacing, and focused tasks carry the identity. iPhone leads;
iPad keeps the same workflows with a sidebar and a centered reading column.

- Use scalable San Francisco text styles, semantic grouped/system backgrounds, and one accessible blue hue, brighter for text on dark surfaces and deeper behind white primary-action labels.
- Space content at 8, 12, 16, 24, and 32 points. App-owned controls have at least 44-point targets; native toolbars retain native sizing.
- Preserve Home, Library, Create, and Settings navigation independently. Home shows one due headline, root decks, and child deck navigation. New Deck and unscoped Add Word belong in Create; show the scoped Add Word action only inside an actual deck, never All Decks or Unassigned. An empty Home keeps Add First Item as its recovery action. Secondary statistics live under Progress.
- Library rows lead with prompts. Answer subtitles appear only when concealment is explicitly disabled. Selection is a deliberate mode; ordinary taps open item details. Saved Responses scrolls with the list.
- Study has one reading column, one horizontal inset, and a fixed keyboard-safe action footer. Mobile content scrolls at its natural type size, including response controls; Read Full Card also opens a dedicated reader. Prompt and revealed answer remain adjacent. Grade labels fill their controls and reflow at accessibility sizes. Full content remains concealed until reveal.
- Authoring uses Item terminology, labeled fields, contextual deck selection, inline feedback, native media pickers, and unsaved-change protection.
- Item Type Studio uses reorderable summaries and focused field editors. Card Setup starts with its preview and concise Layout/Answer Method controls; content, availability, and learning route open focused screens. Draft/reducer validation and atomic save remain shared with Mac.
- Poem and prose builders open from Create → Build Deck and progress from source to preview to import. The obsolete vocabulary builder is removed; Add Word is the vocabulary entry point, with custom item type capture inside it. Settings groups transfer and dictionary packs under Library. Settings and local recordings use native grouped sections. The study-day time lives inline in Settings and saves automatically.

Headless journey and design-system tests cover destinations, answer concealment, and shared color contrast. Check compact/large phones, iPad, light/dark, largest Dynamic Type, reduced motion, rotation, keyboards, and long content by hand when a change affects them. Physical-device media and signed CloudKit acceptance remain separate. Persisted formats and HTTP interfaces remain unchanged.

## Quick vocabulary capture

The capture sheet is an Operate surface: one stable word input, content choices
only when needed, and one fixed Add action. On mobile the footer follows the
keyboard safe area; on Mac it stays at the sheet bottom. Deck, dictionary, and
card-setup controls remain compact above the input. Results and content scroll
independently of those controls. At accessibility text sizes and in short
landscape layouts, the header scrolls too so every control remains reachable. Required fields are visible; optional fields
live under More details. Saving clears the draft and returns focus to the input.

Field mapping belongs to the dictionary–deck pair and is configured separately
from per-word edits. The ordinary capture path never asks for source/destination
field wiring. System typography, semantic colors, native pickers, and 44-point
touch targets preserve the app’s quiet native identity.

## Navigation simplification

Keep the Mac scope toolbar focused on Browse and Add Item. Add Word uses
the File menu with the selected deck as its context.
Delete All Unassigned belongs in the Unassigned sidebar menu, alongside library
management, rather than next to the study actions. Keep its impact confirmation.
These cuts remove duplicate entry points without changing stored items or schedules.

## Unified Statistics

Statistics is one shared Operate surface on Mac, iPhone, and iPad. Overview,
Activity, Memory, and Workload share a model, definitions, Swift Charts, filters,
selection, tables, and CSV exports. Width changes layout, never capabilities.
Mac scope home pairs the due headline and Study action with a quiet “Today so
far” summary of distinct reviewed cards and recorded study time. A neutral
seven-bar “Coming up” chart shows today and the next six study days' current
scheduled cards, including zero days. Label the first bucket “Today”; it includes
overdue and later-today reviews, so intraday scheduling stays visible. Exclude unintroduced cards.
It is scheduling evidence, not simulated repeat workload. iPhone and iPad deck
homes show the same chart in a compact grouped section. Beneath the due
headline, one secondary line splits mixed due work into overdue, due today,
learning, and new. Only once daily limits have used up today's new-card
allowance and eligible new cards remain does it add “Up to N new cards
tomorrow.”: the next study day's regular admission under the same limits, never
the unintroduced pool. Below the
chart, a caption-sized backlog line gives the overdue count and the oldest
card's age, with a plain **View Backlog** link to Statistics → Workload; it
never uses warning color. Ordered courses add a separate **Course progress**
group (next unit and lesson, lessons read, course cards introduced) so reading
progress never reads as card memory. Deck Settings previews a new-card limit
as grouped-form rows of median and range per week, never as a chart. The group uses the
600pt reading column with generous top and inter-section spacing; narrow panes
stack the study and activity groups. Detailed learning-time and progress reports
live in Statistics. Completion screens
link to session statistics rather than repeating totals. Use native typography,
semantic colors, exact accessible values, and explicit coverage/estimate labels.
