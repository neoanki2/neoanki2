import gzip
import importlib.util
import io
import json
import pathlib
import tempfile
import unittest
import unittest.mock
import zipfile


SCRIPT = pathlib.Path(__file__).parents[1] / "ukrainian_morphology.py"
SPEC = importlib.util.spec_from_file_location("ukrainian_morphology", SCRIPT)
MODULE = importlib.util.module_from_spec(SPEC)
assert SPEC.loader is not None
SPEC.loader.exec_module(MODULE)


def encoded(form: str, lemma: str) -> bytes:
    """Morfologik SUFFIX encoding of `lemma` relative to `form`."""
    form_bytes, lemma_bytes = form.encode(), lemma.encode()
    common = 0
    while common < min(len(form_bytes), len(lemma_bytes)) and form_bytes[common] == lemma_bytes[common]:
        common += 1
    return bytes([ord("A") + len(form_bytes) - common]) + lemma_bytes[common:]


def automaton(*sequences: bytes) -> bytes:
    """A CFSA2 trie with explicit labels and addresses that accepts `sequences`."""
    trie: dict = {}
    for sequence in sequences:
        node = trie
        for index, byte in enumerate(sequence):
            final, children = node.get(byte, (False, {}))
            node[byte] = (final or index == len(sequence) - 1, children)
            node = node[byte][1]

    arcs = bytearray()

    def vint(value: int) -> bytes:
        result = bytearray()
        while True:
            byte = value & 0x7F
            value >>= 7
            result.append(byte | (0x80 if value else 0))
            if not value:
                return bytes(result)

    def emit(node: dict) -> int:
        if not node:
            return 0
        targets = {byte: emit(children) for byte, (_, children) in node.items()}
        offset = len(arcs)
        for position, (byte, (final, _)) in enumerate(sorted(node.items())):
            flags = (MODULE.ARC_LAST if position == len(node) - 1 else 0) | (MODULE.ARC_FINAL if final else 0)
            arcs.extend([flags, byte])
            arcs.extend(vint(targets[byte]))
        return offset

    # Offset 0 holds the arc that points to the root; reserve room for a 4-byte address.
    arcs.extend(b"\0" * 6)
    root = emit(trie)
    pointer = bytearray([MODULE.ARC_LAST, 0]) + vint(root)
    arcs[: len(pointer)] = pointer
    return MODULE.CFSA2_MAGIC + bytes([MODULE.CFSA2_VERSION, 0, 7, 0]) + bytes(arcs)


ROWS = [("лісі", "ліс", "noun:inanim:m:v_mis"), ("мене", "я", "noun:anim:s:v_rod:&pron:pers:1"),
        ("києва", "Київ", "noun:inanim:m:v_rod:prop:geo")]
SEQUENCES = [f"{form}+".encode() + encoded(form, lemma) + f"+{tag}".encode() for form, lemma, tag in ROWS]


class UkrainianMorphologyTests(unittest.TestCase):
    def test_suffix_decoding(self):
        for (form, lemma, tag), sequence in zip(ROWS, SEQUENCES):
            self.assertEqual(MODULE.decode(sequence, ord("+")), (form, lemma, tag))
        self.assertIsNone(MODULE.decode(b"broken", ord("+")))

    def test_automaton_lists_every_sequence(self):
        self.assertEqual(sorted(MODULE.CFSA2(automaton(*SEQUENCES)).sequences()), sorted(SEQUENCES))
        with self.assertRaises(ValueError):
            MODULE.CFSA2(b"\\fsa\x05" + b"\0" * 8)

    def test_jar_extraction_writes_sorted_rows_and_source_outside_the_repository(self):
        with tempfile.TemporaryDirectory() as directory:
            root = pathlib.Path(directory)
            jar = root / "morfologik-ukrainian-search.jar"
            with zipfile.ZipFile(jar, "w") as archive:
                archive.writestr(MODULE.DICTIONARY_MEMBER, automaton(*SEQUENCES))
                archive.writestr(MODULE.INFO_MEMBER, "fsa.dict.separator=+\nfsa.dict.encoding=utf-8\nfsa.dict.encoder=SUFFIX\n")
            output = root / "uk-morphology.tsv.gz"
            self.assertEqual(MODULE.main(["--input", str(jar), "--output", str(output)]), 0)
            with gzip.open(output, "rt", encoding="utf-8") as table:
                rows = [line.rstrip("\n").split("\t") for line in table]
            self.assertEqual(rows, sorted([form, lemma, tag.split(":")[0], tag] for form, lemma, tag in ROWS))
            source = json.loads((root / "uk-morphology.tsv.gz.source.json").read_text(encoding="utf-8"))
            self.assertIn("CC BY-NC-SA 4.0", source["license"])
            self.assertIn("NC/SA", source["use"])
            self.assertEqual(source["rows"], 3)

    def test_refuses_to_write_into_the_repository(self):
        with tempfile.TemporaryDirectory() as directory:
            jar = pathlib.Path(directory) / "input.jar"
            jar.write_bytes(b"")
            with self.assertRaises(SystemExit), unittest.mock.patch("sys.stderr", io.StringIO()):
                MODULE.main(["--input", str(jar), "--output", str(MODULE.REPOSITORY / "uk-morphology.tsv.gz")])
            self.assertFalse((MODULE.REPOSITORY / "uk-morphology.tsv.gz").exists())

    def test_other_encoders_are_rejected(self):
        with tempfile.TemporaryDirectory() as directory:
            jar = pathlib.Path(directory) / "input.jar"
            with zipfile.ZipFile(jar, "w") as archive:
                archive.writestr(MODULE.DICTIONARY_MEMBER, automaton(*SEQUENCES))
                archive.writestr(MODULE.INFO_MEMBER, "fsa.dict.encoder=INFIX\n")
            with self.assertRaises(ValueError):
                list(MODULE.entries(jar))


if __name__ == "__main__":
    unittest.main()
