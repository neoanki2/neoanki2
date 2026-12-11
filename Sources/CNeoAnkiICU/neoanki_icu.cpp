// The C interface of include/CNeoAnkiICU.h over the vendored ICU common library.
#include "CNeoAnkiICU.h"

#include "unicode/ubrk.h"
#include "unicode/uscript.h"
#include "unicode/uversion.h"

int32_t neoanki_icu_breaks(int32_t kind, const char *locale, const uint16_t *text, int32_t length,
                           int32_t *boundaries, int32_t *statuses, int32_t capacity, int32_t *error) {
    UErrorCode status = U_ZERO_ERROR;
    UBreakIterator *iterator = ubrk_open(static_cast<UBreakIteratorType>(kind), locale,
                                         reinterpret_cast<const UChar *>(text), length, &status);
    if (U_FAILURE(status)) {
        *error = status;
        return -1;
    }
    int32_t count = 0;
    for (int32_t boundary = ubrk_first(iterator); boundary != UBRK_DONE && count < capacity; boundary = ubrk_next(iterator)) {
        if (count > 0) statuses[count - 1] = ubrk_getRuleStatus(iterator);
        boundaries[count++] = boundary;
    }
    ubrk_close(iterator);
    *error = U_ZERO_ERROR;
    return count;
}

int32_t neoanki_icu_script(int32_t codepoint) {
    UErrorCode status = U_ZERO_ERROR;
    return uscript_getScript(codepoint, &status);
}

int32_t neoanki_icu_has_script(int32_t codepoint, int32_t script) {
    return uscript_hasScript(codepoint, static_cast<UScriptCode>(script)) ? 1 : 0;
}

void neoanki_icu_version(uint8_t version[4]) {
    u_getVersion(version);
}
