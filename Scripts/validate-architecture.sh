#!/usr/bin/env bash
set -euo pipefail

if ! command -v rg >/dev/null 2>&1; then
  echo "Architecture validation requires ripgrep (rg); install it before running this gate." >&2
  exit 127
fi

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
FAILURES=0

reject_matches() {
  local description="$1"
  shift
  local matches status=0
  matches=$(rg -n "$@") || status=$?
  case "$status" in
    0)
      echo "Architecture violation: $description" >&2
      echo "$matches" >&2
      FAILURES=1
      ;;
    1) ;; # ripgrep distinguishes no matches from a failed scan.
    *)
      echo "Architecture validation could not scan: $description (rg exit $status)." >&2
      exit "$status"
      ;;
  esac
}

reject_imports() {
  reject_matches "$3" "^import ($2)$" "$ROOT/$1" "${@:4}"
}

reject_imports "Sources/NeoAnkiApplication" "SwiftUI|AppKit|UIKit|CloudKit" \
  "NeoAnkiApplication must remain platform and UI neutral."
reject_imports "Sources/NeoAnkiFeatures" "SwiftUI|AppKit|UIKit|CloudKit" \
  "NeoAnkiFeatures must remain platform neutral."
# RubyText is SharedUI's one platform adapter: Core Text ruby drawing must resolve
# the native NSColor/UIColor attributes in the strings each shell builds.
reject_imports "Sources/NeoAnkiSharedUI" "AppKit|UIKit|CloudKit" \
  "NeoAnkiSharedUI must use shared SwiftUI APIs and explicit adapters." \
  --glob '!RubyText.swift'
# SwiftUI re-exports AppKit/UIKit, so also reject platform services by name.
reject_matches "NeoAnkiSharedUI cannot wrap platform views or services; shells own them and inject actions." \
  "\\b(NS|UI)(ViewRepresentable|ViewControllerRepresentable|Pasteboard|Workspace|Application)\\b" \
  "$ROOT/Sources/NeoAnkiSharedUI"
reject_imports "Sources/NeoAnkiCloudSync" "SwiftUI|AppKit|UIKit" \
  "NeoAnkiCloudSync cannot own presentation code."
reject_imports "Sources/NeoAnkiReading" "SwiftUI|AppKit|UIKit|CloudKit|NeoAnkiAPI|NeoAnkiApplication" \
  "NeoAnkiReading must stay a pure, UI-free language library."
reject_imports "NeoAnkiCore/Sources/NeoAnkiCore" "SwiftUI|AppKit|UIKit|CloudKit" \
  "NeoAnkiCore cannot depend on UI or cloud transports."
reject_matches "Headless libraries (API, timed media, vocabulary packs) cannot import UI or CloudKit." \
  "^import (SwiftUI|AppKit|UIKit|CloudKit)$" \
  "$ROOT/Sources/NeoAnkiAPI" "$ROOT/Sources/NeoAnkiTimedMedia" "$ROOT/Sources/NeoAnkiVocabularyKit"

reject_matches "ContentView navigation must use AppSession." \
  "@State private var is(AddingItem|ManagingTemplates|Studying|Browsing|ShowingImport|ShowingDeckBuilder|ShowingVocabularyPacks|AddingFromVocabulary)" \
  "$ROOT/Sources/NeoAnki2/ContentView.swift"

reject_matches "Only SQLite repository adapters may mention ItemStore in Application." \
  "ItemStore" "$ROOT/Sources/NeoAnkiApplication" \
  --glob '!LibraryRepository.swift' \
  --glob '!LocalAPILibrary.swift'

reject_matches "The HTTP adapter must depend on LocalAPILibrary, not SQLite persistence." \
  "ItemStore|SQLiteLibraryRepository" "$ROOT/Sources/NeoAnkiAPI"

reject_matches "UI features must receive application capabilities, not persistence." \
  "ItemStore|SQLiteLibraryRepository" "$ROOT/Sources/NeoAnki2" \
  --glob '!NeoAnki2App.swift'

reject_matches "Shared features and mobile UI must use repository capabilities." \
  "ItemStore|SQLiteLibraryRepository" "$ROOT/Sources/NeoAnkiFeatures" "$ROOT/Sources/NeoAnkiIOS"

reject_matches "The composition root must construct SQLiteLibraryRepository, not ItemStore." \
  "ItemStore" "$ROOT/Sources/NeoAnki2/NeoAnki2App.swift"

reject_matches "Bundled deck builders prepare drafts; the host persists them." \
  "ItemStore|SQLiteLibraryRepository" "$ROOT/Sources/PoemDeckBuilder" "$ROOT/Sources/ProseDeckBuilder"

reject_matches "Feature models must not publicly vend a library capability; expose actions or child features." \
  "^[[:space:]]*(public|package)[[:space:]]+(let|var)[[:space:]]+library[[:space:]]*:" \
  "$ROOT/Sources/NeoAnkiFeatures"

reject_matches "Presentation must not reach through a feature model to its repository." \
  "\\b(model|itemsModel|decksModel|libraryModel)\\.library\\b" \
  "$ROOT/Sources/NeoAnki2" "$ROOT/Sources/NeoAnkiIOS" "$ROOT/Sources/NeoAnkiSharedUI"

reject_matches "Scrolling text documents must be installed by NativeTextEditorPolicy." \
  '\.(documentView|isVerticallyResizable|isHorizontallyResizable|widthTracksTextView)[[:space:]]*=' \
  "$ROOT/Sources/NeoAnki2" "$ROOT/Sources/NeoAnkiTextEditing" \
  --glob '!NativeTextEditorPolicy.swift'

reject_matches "Native text editors must own their text system, not transplant a scrolling factory document." \
  'scrollableTextView[[:space:]]*\(' \
  "$ROOT/Sources/NeoAnki2" "$ROOT/Sources/NeoAnkiTextEditing"

if [ "$FAILURES" -ne 0 ]; then
  exit 1
fi

echo "Architecture boundaries passed."
