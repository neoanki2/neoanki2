import pathlib
import sys
import unittest

sys.path.insert(0, str(pathlib.Path(__file__).parents[1]))
from english_frequency import read_cbpack, wordfreq_frequencies  # noqa: E402
from normalize_learning_dictionaries import usage_count  # noqa: E402


def msgpack(value):
    """A minimal MessagePack encoder for the test data."""
    if isinstance(value, str):
        data = value.encode()
        return (bytes([0xA0 | len(data)]) if len(data) < 32 else b"\xd9" + bytes([len(data)])) + data
    if isinstance(value, int):
        return bytes([value]) if 0 <= value < 128 else b"\xcd" + value.to_bytes(2, "big")
    if isinstance(value, list):
        head = bytes([0x90 | len(value)]) if len(value) < 16 else b"\xdc" + len(value).to_bytes(2, "big")
        return head + b"".join(map(msgpack, value))
    if isinstance(value, dict):
        return bytes([0x80 | len(value)]) + b"".join(msgpack(k) + msgpack(v) for k, v in value.items())
    raise TypeError(value)


def entry(word, part, usage=None, frequency=None):
    traits = [{"name": "partOfSpeech", "value": part}]
    if usage:
        traits.append({"name": "neoanki.usageCount", "value": str(usage)})
    result = {"canonicalForm": {"text": {"value": word, "language": "en"}, "grammaticalFeatures": traits},
              "forms": [], "senses": []}
    if frequency is not None:
        result["frequency"] = frequency
    return result


class WordfreqTests(unittest.TestCase):
    def test_cbpack_buckets_are_centibels(self):
        data = msgpack([{"format": "cB", "version": 1}, ["the"], [], ["of", "and"]])
        table = read_cbpack(data)
        self.assertEqual(table["the"], 1.0)
        self.assertAlmostEqual(table["and"], 10 ** -0.02)
        with self.assertRaises(ValueError):
            read_cbpack(msgpack([{"format": "other", "version": 1}]))

    def test_words_oanc_lacks_get_a_predicted_count_on_their_most_used_entry(self):
        smartphone = entry("smartphone", "noun")
        theatre_noun, theatre_verb = entry("theatre", "noun", usage=3), entry("theatre", "verb")
        come = entry("come", "verb", usage=4067, frequency=4103.0)
        come_noun = entry("come", "noun", usage=36)
        london = entry("London", "proper noun")
        putting = entry("putting", "noun")
        entries = [smartphone, theatre_verb, theatre_noun, come, come_noun, london, putting]
        table = {"smartphone": 1e-5, "theatre": 3e-5, "come": 6e-4, "london": 1e-4, "putting": 1e-4}
        self.assertEqual(wordfreq_frequencies(entries, table, 3_890_000, usage_count, skip={"putting"}), 2)
        self.assertEqual(smartphone["frequency"], 38.9)
        self.assertEqual(theatre_noun["frequency"], 116.7)
        self.assertNotIn("frequency", theatre_verb)
        # OANC's own count stays, and no other entry of the word gains one.
        self.assertEqual(come["frequency"], 4103.0)
        self.assertNotIn("frequency", come_noun)
        self.assertNotIn("frequency", london)
        self.assertNotIn("frequency", putting)


if __name__ == "__main__":
    unittest.main()
