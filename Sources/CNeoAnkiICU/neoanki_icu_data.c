// The ICU data package NeoAnkiReading uses (data/neoanki-icu.dat, made by
// Scripts/build-reading-icu-data.py), linked in as ICU's common data, so ICU never reads files.
#include "unicode/utypes.h"

#pragma clang diagnostic ignored "-Wc23-extensions"
__attribute__((aligned(16), visibility("hidden")))
const unsigned char U_ICUDATA_ENTRY_POINT[] = {
#embed "data/neoanki-icu.dat"
};
