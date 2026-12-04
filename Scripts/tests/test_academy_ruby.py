import importlib.util
from pathlib import Path
import sys
import unittest


spec = importlib.util.spec_from_file_location(
    "academy_ruby", Path(__file__).resolve().parents[1] / "migrate-academy-ruby.py"
)
ruby = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = ruby
spec.loader.exec_module(ruby)


class AcademyRubyTests(unittest.TestCase):
    def test_book_ruby_uses_explicit_markup_and_keeps_parentheses(self):
        source = 'syntax: "田中[!たなか] さんが来ました（例） 。"'
        projections = ruby.markup_projections(source)
        spans = [{"text": "田中（たなか）さんが来ました（例）。", "styles": ["bold"]}]
        text, inserted = ruby.source_surface(spans)
        matches = ruby.match_readings([text], projections, source)[0]
        migrated, changes = ruby.migrate_spans(spans, ruby.map_source_readings(matches, inserted))
        self.assertEqual(len(changes), 1)
        self.assertEqual(migrated, [
            {"text": "田中", "styles": ["bold"], "ruby": {"reading": "たなか"}},
            {"text": "さんが来ました（例）。", "styles": ["bold"]},
        ])

    def test_parenthetical_text_in_source_can_be_ambiguous(self):
        source = 'syntax: "田中[!たなか]", children: "Please type 田中（たなか）."'
        self.assertEqual(ruby.markup_projections(source), [])

    def test_counting_already_annotated_names_stays_stable(self):
        source = '"syntax": "田中[!たなか]"'
        spans = [{"text": "田中", "ruby": {"reading": "たなか"}}, {"text": "と田中（たなか）"}]
        text, inserted = ruby.source_surface(spans)
        matches = ruby.match_readings([text], ruby.markup_projections(source), source)[0]
        self.assertEqual(ruby.map_source_readings(matches, inserted), [])

    def test_only_confirmed_empty_card_reading_is_removed(self):
        parser = ruby.CardHTML()
        parser.feed(
            '<div class="CardWord"><ruby><span class="migaku-surface">かな</span>'
            '<rt>\u200b</rt></ruby><span class="migaku-surface">（例）</span></div>'
        )
        projection = parser.project(ruby.WORD)
        self.assertEqual(projection.text, "かな（）（例）")
        spans, changes = ruby.migrate_spans([{"text": projection.text}], projection.readings)
        self.assertEqual(len(changes), 1)
        self.assertEqual("".join(span["text"] for span in spans), "かな（例）")
