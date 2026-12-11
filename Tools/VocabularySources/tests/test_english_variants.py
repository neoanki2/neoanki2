import json
import pathlib
import sys
import unittest

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1]))

from english_variants import VariantCollector, sense_targets  # noqa: E402

OEWN = {"choose", "music", "today", "develop", "be", "there", "woman", "done", "as", "too",
        "shew", "colour", "color", "hold up"}


def record(word, *senses, pos="verb", lang_code="en"):
    return {"word": word, "pos": pos, "lang_code": lang_code, "senses": list(senses)}


def alt(target, *tags, gloss=None):
    return {"glosses": [gloss or f"Alternative form of {target}"], "tags": list(tags),
            "alt_of": [{"word": target}]}


def select(*records, deny=None):
    collector = VariantCollector()
    for item in records:
        collector.add(item)
    return collector.select(OEWN) if deny is None else collector.select(OEWN, deny)


class SenseTests(unittest.TestCase):
    def test_tagged_alt_of(self):
        self.assertEqual(sense_targets(alt("Choose", "obsolete")), ("choose", {"obsolete"}))

    def test_gloss_without_alt_of(self):
        sense = {"glosses": ["Dated spelling of today."], "tags": ["not-comparable"]}
        self.assertEqual(sense_targets(sense), ("today", {"dated"}))
        sense = {"glosses": ["Obsolete form of hold up."]}
        self.assertEqual(sense_targets(sense), ("hold up", {"obsolete"}))

    def test_rejections(self):
        self.assertIsNone(sense_targets(alt("choose")))  # no archaic/obsolete/dated tag
        self.assertIsNone(sense_targets(alt("choose", "rare")))
        self.assertIsNone(sense_targets(alt("choose", "obsolete", "misspelling")))
        self.assertIsNone(sense_targets({"glosses": ["To pick."], "tags": ["obsolete"]}))


class SelectionTests(unittest.TestCase):
    def test_keeps_clean_variants(self):
        table = select(
            record("chuse", alt("choose", "obsolete")),
            record("musick", alt("music", "archaic"), pos="noun"),
            record("to-day", {"glosses": ["Dated spelling of today."]}, pos="adv"),
            record("develope", alt("develop", "obsolete"), alt("develop", "archaic")),
        )
        self.assertEqual(table, {
            "chuse": {"target": "choose", "tags": ["obsolete"]},
            "develope": {"target": "develop", "tags": ["archaic", "obsolete"]},
            "musick": {"target": "music", "tags": ["archaic"]},
            "to-day": {"target": "today", "tags": ["dated"]},
        })

    def test_every_sense_must_be_archaic_alt_of(self):
        table = select(record("chuse", alt("choose", "obsolete"),
                              {"glosses": ["A kind of hunting ground."]}))
        self.assertEqual(table, {})

    def test_other_pos_records_count(self):
        table = select(record("chuse", alt("choose", "obsolete")),
                       record("chuse", {"glosses": ["A hunting ground."]}, pos="noun"))
        self.assertEqual(table, {})

    def test_ignored_pos_records_do_not_reject(self):
        table = select(record("chuse", alt("choose", "obsolete")),
                       record("chuse", {"glosses": ["A surname."]}, pos="name"))
        self.assertEqual(list(table), ["chuse"])

    def test_one_target_only(self):
        table = select(record("chuse", alt("choose", "obsolete"), alt("music", "obsolete")))
        self.assertEqual(table, {})

    def test_target_must_be_oewn_spelling(self):
        self.assertEqual(select(record("skurrie", alt("skurry", "obsolete"))), {})

    def test_variant_must_not_be_oewn_spelling(self):
        # shew is an OEWN verb in its own right; color is OEWN's American spelling.
        self.assertEqual(select(record("shew", alt("show", "archaic")),
                                record("color", alt("colour", "dated"))), {})

    def test_variant_must_be_lowercase_english_and_long_enough(self):
        self.assertEqual(select(record("Chuse", alt("choose", "obsolete")),
                                record("chuse", alt("choose", "obsolete"), lang_code="enm"),
                                record("ae", alt("as", "obsolete"))), {})

    def test_deny_list(self):
        records = [
            record("our", alt("are", "dated"), pos="pron"),
            record("their", alt("there", "obsolete"), pos="det"),
            record("women", alt("woman", "obsolete"), pos="noun"),
            record("don't", alt("done", "obsolete")),
            record("to", alt("too", "archaic"), pos="adv"),
        ]
        oewn = OEWN | {"are"}
        collector = VariantCollector()
        for item in records:
            collector.add(item)
        self.assertEqual(collector.select(oewn), {})
        self.assertEqual(set(collector.select(oewn, deny=frozenset())),
                         {"our", "their", "women", "don't"})  # "to" is also shorter than 3

    def test_add_lines(self):
        line = json.dumps(record("surprize", alt("surprise", "obsolete")))
        collector = VariantCollector().add_lines([line])
        self.assertEqual(collector.select({"surprise"}), {"surprize": {"target": "surprise", "tags": ["obsolete"]}})


if __name__ == "__main__":
    unittest.main()
