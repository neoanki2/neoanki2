---
title: Content and media
description: Author text, documents, numbers, cloze blanks, images, GIFs, audio, and video in formats NeoAnki2 validates.
audience: user
nav_order: 4
parent: User Guide
---

# Content and media

During native study, playing audio or video and actively recording keep the
learning timer active beyond its two-minute inactivity cutoff. Animated images
do not suspend that cutoff. Previewing media in the library or editing media
fields does not count as learning time. See [Learning time](../learning-time/).

For photo-to-name cards, create an item type with an Image field and a Text
field, then configure the image as the question and the name as the answer.
On iPhone or iPad, use **Camera**, **Photos**, or **Files** in the Image field;
on Mac, choose or drop an image file. You can attach the photo before typing
its name. The editor shows a preview. Visual descriptions are optional for
images, GIFs, and image occlusion; descriptions you enter are saved with the image.
Leaving the description empty still lets you save and reopen an attached image.
A description helps identify the image when using VoiceOver.

An item type can define Text, Rich Text, Document, Number, Checkbox, Cloze,
Image Occlusion, Study Exercise, Image, GIF, Audio, and Video fields. The field type controls
authoring, validation, storage, and native rendering. Creating the definition inside a deck makes those fields
available when adding items there. Reusing the same type in another deck links
its fields and Card setups; choose an independent copy when the decks need to
change separately. Detaching a type does not convert or remove stored numbers,
text, cloze blanks, or media from existing items.

Use a Study Exercise field to ask learners to type one or more targets, type a
rewrite, or choose an answer. The field stores the prompt and accepted answers
or the correct option.

## Text

Enter one or more lines in the field editor. Empty or whitespace-only content
does not satisfy a required field. Text is stored as native content rather
than HTML, and may carry language metadata when it came from an import.

On Mac, the Text editor exposes the same semantic formatting controls as Rich Text.
Unformatted input remains plain text; applying a style preserves it as rich
spans. On iPhone and iPad, an existing Text value with formatting opens with
formatting controls so typing does not remove its styles or links. Editing
another field preserves untouched text, language metadata, media, and masks.
On every device, a pasted link is kept only if it is an HTTP, HTTPS, or email
link; anything else stays as plain text.

On Mac, text fields support normal typing, selection, clipboard commands, and
**Command-Z** / **Shift-Command-Z** for undo and redo. These commands edit the
focused text even while a study session or image-mask editor is open. The one
exception is a study answer field that focused itself as its card appeared:
until you type in it, Command-Z undoes the last grade.
Pasting into a rich-text field inserts the clipboard's plain-text content;
apply formatting with the editor toolbar afterward.

Poem, prose, and vocabulary-definition editors use plain text, with native
**Edit > Find**, spelling controls, wrapping, and scrolling. Return adds a new
line; Tab and Shift-Tab move between form controls. Source editors retain their
selection and undo history when you review cards and return to the text.

## Rich text

Select text and use the formatting toolbar:

- **Bold**
- **Italic**
- **Underline**
- **Strikethrough**
- **Highlight**
- **Code**
- **Superscript** and **Subscript**
- **Small**, **Default**, and **Large** relative sizes
- Adaptive system text colors
- **Add Link** and **Remove Link**
- **Clear Formatting**

Formatting travels with rich text when you sync or export a deck.

To put a reading above a word, select the base text on one line and choose
**Add Reading**. On Mac this is under **More Formatting**. On iPhone and iPad,
find it in the Rich Text selection menu. The reading stays attached to the
selected text when you study or share the item.

A reading you add this way is always shown. Content from a course, a portable
deck, or the local API can instead mark a reading to show on request: the word
has a faint dotted underline, and tapping or clicking it shows or hides the
reading without moving the text. Turn on **Show all readings** to show them
all; see [Readings shown on request](../courses/#readings-shown-on-request).

Clicking an active style removes it. Highlight and Code are mutually exclusive
when applied through the toolbar, as are Superscript and Subscript. Colors are
derived from the adaptive macOS system palette and contrast-adjusted for
readability in light and dark appearances. Links accept HTTP, HTTPS, and email
addresses. Cards on Mac, iPhone, and iPad open only those links, and show
anything else, such as a `javascript:` or `file:` link, as plain text.
Content from a course, a portable deck, or the local API can also link to
another item in the library with a `neoanki://item/<UUID>` link. These links
are kept with the content, but tapping one doesn't open the item yet. Formatting is stored semantically and rendered with native macOS
typography; arbitrary fonts, arbitrary RGB values, HTML, CSS, and embedded web
content are not supported.

## Documents

A **Document** field holds long, structured content such as a course lesson.
The built-in **Lesson** item type uses one for its **Content**; any item type
can add one in Item Type Studio. A document is a list of blocks:

- **Paragraph** and **Heading** (levels 1 to 3, optionally numbered, such as
  "2. Particles").
- **List**, bulleted or numbered 1, 2, 3, a, b, c, or A, B, C, starting at a
  number you choose.
- **Table**, with header cells and cells that span rows or columns. Each
  column is as wide as its content; long text wraps to fit the window, and
  a table that still doesn't fit scrolls sideways.
- **Callout**, a highlighted box marked as a note, tip, warning, correct
  example, or incorrect example. Each kind has its own icon and color, and
  VoiceOver names the kind.
- **Example**, a sentence with an optional translation and recording.
- **Media**: an image, GIF, audio clip, or video with an optional caption.
- **Collapsible section**, closed until you open it.
- **Divider**.

Text inside blocks uses the same formatting, readings, links, and languages as
[rich text](#rich-text). A sentence can contain small play buttons for its
recordings. Long documents appear progressively as you scroll.

### Edit a document

The item editor shows a document as a list of blocks on Mac, iPhone, and iPad.

1. Choose **Add Block** and pick a block type, or open a block's actions menu
   and choose **Insert Below**.
2. Type the block's text. Headings have a level control, lists a style picker,
   a **Starts at** control, and **Add Item**, and callouts a kind picker and an
   optional title.
3. For a table, choose a cell to edit it below the grid. Use **Add Row**,
   **Add Column**, **Remove Row**, and **Remove Column**, and **Header row** to
   mark the first row as headings.
4. Use the actions menu to **Move Up**, **Move Down**, or **Delete Block**.
5. Save the item.

The document editor has its own **Undo** and **Redo** buttons for block
changes; Command-Z doesn't undo them. If a change breaks a rule below, the
editor shows a message and the item can't be saved until you fix it. Adding or removing rows and columns in a table with merged cells
can do this.

You can't add new media blocks, example recordings, or inline recordings in
the editor yet. Existing ones stay; edit a media block's caption, and remove
media with **Delete Block** or a recording with its remove button.

A document can have at most:

- 8 levels of nested blocks;
- 5,000 blocks, list items, and table cells together;
- 256 KiB of content, not counting the media files themselves; and
- tables of 500 rows and 32 columns.

Search matches a document's text. A deck that contains a document exports as
portable deck version 12; see [Import and export](../import-export/).

## Numbers

Enter a number the way your device's region writes it, such as `42`, `-3,5`
with a comma decimal separator, or `1e6`. A plain `3.5` is accepted too when
your region's format can't read it. Mac, iPhone, and iPad read numbers the same
way. NeoAnki2 stores the numeric value, not its original spelling, and shows it
with your region's decimal separator and no thousands grouping, so the editor
reads back exactly what it shows. Non-numeric text cannot satisfy a
required Number field. Populated Number fields must be finite: values such
as infinity and NaN cannot be saved, even in an optional field.

Library search matches a stored number in a region-independent form such as
`3.5`, whichever decimal separator your locale displays. Media is searchable by
its description; duplicate checks compare media by file content instead.

Number fields behave identically in ordinary Item Types and types included with
an imported deck. Selecting a deck can recommend its included type, but it does
not change numeric parsing, validation, storage, or display.

Use a Text field instead when leading zeroes or exact source formatting are
meaningful. The item type starters use Text, Rich Text, Checkbox, Cloze, Image
Occlusion, and Audio fields; add a Number field to any starter copy in Item
Type Studio when a value should be numeric. To group items by a value that is
not studied, such as a chapter or source, use tags rather than an extra field;
see [Add tags](../authoring-items/#add-tags).

## Cloze blanks

A Cloze field stores text plus explicit blank ranges; do not type Anki
{% raw %}`{{c1::...}}`{% endraw %} markup.

1. Enter the complete sentence or passage.
2. Select the text to hide.
3. In **Add to**, keep **New group** or choose an existing group.
4. Choose **Mark Blank**.
5. Add a **Hint** to tell the learner what goes in that blank. Change its group
   if it should be studied with other blanks.

If no text is selected, **Mark Blank** uses the last word. Blanks in the same
group are concealed and tested together; each distinct group can generate its
own cloze card. Use the minus button to remove one blank or **Clear Blanks** to
remove all of them. The cloze editor has the same controls on Mac, iPhone, and
iPad.

NeoAnki2 adjusts blank positions as text is edited. If an edit crosses a
blank's boundary, that blank is removed and the editor asks you to mark it
again. Overlapping or otherwise invalid ranges are rejected. A required Cloze
field must have both non-empty text and at least one blank. New or edited gaps
need a cue. Vocabulary Sets supply the saved meaning as the cue.

List columns support text, rich text, numbers, checkboxes, and Cloze blanks.
Map a selected column into the prompt or answer in Card Setup. With **Type an
answer**, a Cloze card checks the selected blank group. An Image Occlusion card
checks the answer text saved on its selected masks.

## Image occlusion

Use **Image Occlusion** when you want to recall labels or details in a diagram.
In Item Types, choose the **Image Occlusion** starter, or add an Image Occlusion
field and matching Card setup to a custom type. The starter is created only
when you choose it.

1. Add an item, choose an image from Files (or Photos on iPhone/iPad), and open
   the mask editor.
2. Optionally enter an image description that explains the diagram without giving away
   the masked answers.
3. Draw rectangles over the details to hide, or choose **Add Region** and edit
   its position and size as percentages of the image.
4. Use **Select / Move** to drag a region. Drag its corner handle to resize it.
   Select regions in the list and use **Group Into** to test them together.
   **Ungroup** gives selected regions their own new cards.
5. Choose **Hide all, reveal one** (the default) to keep other groups covered,
   or **Hide one, reveal one** to leave the other groups visible.
6. Use **Preview Cards** to inspect a group before and after revealing it.
   Optional region answer text appears only after reveal.
7. Choose **Done**, then save the item. Each distinct group generates one card.

Undo and redo apply to mask edits. Zoom controls enlarge the canvas; turn on **Pan Image** to scroll
without editing masks. **Remove Image** clears an optional field after confirmation. Cancel discards the mask editor's draft. Replacing an image asks for
confirmation, clears its masks, and allocates new groups. Moving or resizing
existing masks, changing descriptions, or switching masking modes preserves
matching cards' review history. Grouping keeps the destination group's history;
ungrouping creates new cards.

During study, the numbered outline identifies the group to recall. **Show
Answer** reveals it, then grade your recall normally. Overlapping masks reveal
the tested group's full area. If the image file isn't on this device, the card
says whether it is downloading from iCloud or missing and offers a download
action when sync can fetch it. An image that can't be read shows a repair message.
Image occlusion supports still images and rectangular masks.

## Attach media

Media fields accept one file each.

1. Drag a file from Finder onto the dashed drop area, or choose **Choose
   File…**.
2. Wait for the preview or filename to appear.
3. Optionally enter a description.
4. Save the item.

[![Media attached to an item]({{ site.baseurl }}/assets/screenshots/item-media.png)]({{ site.baseurl }}/assets/screenshots/item-media.png)

**Remove** clears the attachment and its description from the field. Choosing
another file replaces the current attachment.

The system file chooser offers these formats:

- **Audio:** M4A, MP3, WAV, AAC, and CAF
- **Image:** raster formats supported by your device, including PNG, JPEG, HEIC, TIFF, WebP, and AVIF when available
- **GIF:** GIF
- **Video:** MP4, M4V, and QuickTime MOV

Choose **Paste** beside an Image field to attach a copied image on Mac,
iPhone, or iPad. Copy the image itself; copying its URL does not download it.
Pasting is also available for image occlusion fields. Replacing an occlusion
image still asks before clearing its masks.

Photos, Files, camera images, pasted images, and Mac file drops are prepared
on your device. Large images are resized proportionally to a maximum 4,096-pixel
long edge and compressed to fit the stored-image limit. Transparency is preserved,
and re-encoded images have their source metadata removed. Small supported images
keep their original bytes. Your original photo or file is unchanged.

The app checks actual image contents, so a misleading filename does not prevent
a decodable image from attaching. Other media and deck imports retain their
extension and file-signature checks.

M4A recordings remain audio when their container also lists generic MP4
compatibility. The same validation applies when downloading them from iCloud.
A synced item can appear before its attachment. Study cards, editor previews,
and image occlusion cards then say whether the file is downloading, not
downloaded yet, or not in iCloud, and offer **Download from iCloud** or **Retry
Download** where sync can fetch it. The view refreshes automatically when the
verified file arrives. To find every affected item, use **Check Missing Media**;
see [Missing attachments](../sync-reminders-widgets/#missing-attachments).
The check reads only items that have attachment fields and compares them with a
single listing of the media folder, so it finishes quickly in a large library.

Stored attachment size limits are:

- Audio: 20 MB
- Image: 10 MB
- GIF: 15 MB
- Video: 100 MB

Only regular local files are accepted through file selection. Unsupported or
unreadable images show an error and preserve the existing attachment. Preparation
shows progress, and saving waits until it finishes. Images in deck imports and
other media retain their existing size limits without automatic optimization.

## Write useful descriptions

Image, GIF, and image occlusion descriptions are optional. You can save an
attachment without a description. When provided, the description supplies the
VoiceOver label and may also represent the media in item-list text.

Audio and Video descriptions are optional. They remain in the media reference
and do not rename the source file. Players do not repeat them as visible captions.
During review, their descriptions stay out of accessibility labels until answer
reveal, so a transcript cannot disclose a listening answer. Image descriptions
retain their normal accessibility behavior.

**Play Audio** plays the current card’s recording and restarts it after it ends.
Moving to another card stops the previous recording. Previewing another example
also stops the previous preview.

## Understand media storage

Cleanup verifies saved item and recording references before removing an unused
asset. This includes image occlusion fields and repairs stale ownership counts
left by older sync clients. A shared image remains available until its last
reference is removed.

When an attachment is accepted, NeoAnki2 stores its prepared bytes in:

```text
~/Library/Application Support/neoanki2/media/
```

Files are stored under content-derived names and referenced by the library
database. The original Finder file can be moved or removed after attachment.
Do not rename or edit files inside the app-managed media directory.
**Back Up Library…** includes every media file stored on this device in the same
verified file as the database. A file that is cataloged but not on the device,
such as an attachment iCloud has not downloaded yet, is listed as missing when
you verify the backup. See
[Back up and restore your library](../troubleshooting/#back-up-and-restore-your-library).

Identical bytes can share one stored asset. When an item is deleted or an
attachment is replaced, an asset is removed only after nothing in the library
references it.

iCloud downloads reuse media files already stored on the device and save
progress during large transfers. See [Sync timing](../sync-reminders-widgets/)
for what happens when iOS interrupts a download.

## Preview and study media

In a course lesson, the reader shows the lesson's title, then its other fields
in field order, including its document. Tap an audio control to listen while
keeping your place in the reading. A course can play its practice cards'
recordings in order, such as the word and sentence recordings of converted
Japanese Academy cards; see [Practice audio](../courses/#practice-audio). Use
**Play Audio** to replay a clip. On iPhone, card audio can play in Silent mode.

A Card setup can show a field's name as a small caption above its content; see
[Fill a static layout](../item-types-and-templates/#fill-a-static-layout).

The authoring form previews images and GIFs. Its compact preview represents
audio and video with their media label. Item detail resolves the saved content
in the native reading preview.

During study, Card setups decide whether media is always shown, hidden until the
answer, blurred, played on tap, autoplayed, or looped:

- Images scale to the reading column and can be hidden or blurred.
- GIFs can remain still, play on tap, autoplay, or loop.
- Audio uses the same **Play Audio** and **Pause Audio** controls on Mac,
  iPhone, and iPad. Clips with a playback position slider can be scrubbed.
- Video uses the native video player.

Audio autoplay and GIF animation are suppressed when Reduce Motion is enabled.
These behaviors come from the item type's Card setup; they are not selected in
the item editor.

## Current compatibility limits

Media and rich text are native structured values. NeoAnki2 does not execute
HTML/CSS, import Anki `.apkg` packages, or translate Anki cloze markup. Use the
supported NeoAnki2 fields and import formats instead.
