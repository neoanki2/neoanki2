// Word and sentence boundaries from ICU 78.3, built into NeoAnki2 (icu/, Unicode-3.0 license),
// with the break iterator data it needs (data/neoanki-icu.dat). These are the boundaries
// Chrome's Intl.Segmenter gives, Japanese dictionary breaking included. ICU's own symbols are
// renamed (ubrk_open_78_neoanki, namespace icu_78_neoanki), so they never meet the system's.
#ifndef CNEOANKI_ICU_H
#define CNEOANKI_ICU_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

enum { NEOANKI_ICU_WORDS = 1, NEOANKI_ICU_SENTENCES = 3 };
/// Word rule statuses at or above this mark a word-like segment (letters, numbers, kana, ideographs).
enum { NEOANKI_ICU_WORD_NONE_LIMIT = 100 };
enum { NEOANKI_ICU_SCRIPT_HAN = 17, NEOANKI_ICU_SCRIPT_HIRAGANA = 20 };

/// The boundaries of `text` (UTF-16, `length` units) for `kind` in `locale`: writes up to
/// `capacity` boundary offsets, starting with 0, and each segment's rule status (one fewer),
/// and returns the number of boundaries, or -1 with `error` set. `capacity` = `length` + 1
/// always suffices.
int32_t neoanki_icu_breaks(int32_t kind, const char *locale, const uint16_t *text, int32_t length,
                           int32_t *boundaries, int32_t *statuses, int32_t capacity, int32_t *error);

/// The Script property of a code point (UScriptCode).
int32_t neoanki_icu_script(int32_t codepoint);
/// Whether a code point's Script_Extensions include `script`.
int32_t neoanki_icu_has_script(int32_t codepoint, int32_t script);
/// The ICU version, such as {78, 3, 0, 0}.
void neoanki_icu_version(uint8_t version[4]);

#ifdef __cplusplus
}
#endif

#endif
