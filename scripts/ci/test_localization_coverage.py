#!/usr/bin/env python3
"""Tests for localization_coverage.py and scripts/l10n/catalog_text.py."""
from __future__ import annotations

import json
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "l10n"))

import catalog_text  # noqa: E402
import localization_coverage as coverage  # noqa: E402

CONFIG = {"sourceLanguage": "en", "shipped": ["en", "de", "zh-Hans"], "planned": ["fr", "ru"],
          "internalCatalogs": ["Lab.xcstrings"]}


def unit(value: str, state: str = "translated") -> dict:
    return {"stringUnit": {"state": state, "value": value}}


def plural(**forms: str) -> dict:
    return {"variations": {"plural": {name: unit(text) for name, text in forms.items()}}}


def catalog(**entries: dict) -> dict:
    return {"sourceLanguage": "en", "strings": {key: {"localizations": value} for key, value in entries.items()}}


class CoverageTests(unittest.TestCase):
    def errors(self, catalogs: dict, config: dict = CONFIG) -> list[str]:
        return coverage.analyse(catalogs, config)[0]

    def test_complete_catalog_passes(self) -> None:
        data = catalog(**{"Done": {"en": unit("Done"), "de": unit("Fertig"), "zh-Hans": unit("完成")}})
        self.assertEqual(self.errors({"A.xcstrings": data}), [])

    def test_missing_shipped_language_fails(self) -> None:
        data = catalog(**{"Done": {"en": unit("Done"), "de": unit("Fertig")}})
        self.assertIn("shipped language zh-Hans misses 1 of 1", self.errors({"A.xcstrings": data})[0])

    def test_internal_catalog_is_not_required(self) -> None:
        data = catalog(**{"Done": {"en": unit("Done"), "de": unit("Fertig")}})
        self.assertEqual(self.errors({"Lab.xcstrings": data}), [])

    def test_pending_catalog_must_be_untranslated_or_complete(self) -> None:
        config = {**CONFIG, "pendingCatalogs": {"zh-Hans": ["A.xcstrings"]}}
        none = catalog(Done={"en": unit("Done"), "de": unit("Fertig")})
        self.assertEqual(self.errors({"A.xcstrings": none}, config), [])
        half = catalog(Done={"en": unit("Done"), "de": unit("Fertig"), "zh-Hans": unit("完成")},
                       Open={"en": unit("Open"), "de": unit("Offen")})
        self.assertIn("translate the whole catalog", self.errors({"A.xcstrings": half}, config)[0])
        whole = catalog(Done={"en": unit("Done"), "de": unit("Fertig"), "zh-Hans": unit("完成")})
        self.assertIn("remove the catalog", self.errors({"A.xcstrings": whole}, config)[0])

    def test_planned_language_may_not_appear(self) -> None:
        data = catalog(Done={"en": unit("Done"), "de": unit("Fertig"), "zh-Hans": unit("完成"), "fr": unit("OK")})
        self.assertIn("planned language fr", self.errors({"A.xcstrings": data})[0])

    def test_unknown_language_fails(self) -> None:
        data = catalog(Done={"en": unit("Done"), "de": unit("Fertig"), "zh-Hans": unit("完成"), "xx": unit("?")})
        self.assertTrue(any("not in scripts/l10n/languages.json" in e for e in self.errors({"A.xcstrings": data})))

    def test_placeholders_must_match_by_position(self) -> None:
        ok = catalog(**{"%1$@ in %2$@": {"en": unit("%1$@ in %2$@"), "de": unit("%1$@ in %2$@"),
                                         "zh-Hans": unit("%2$@时间 %1$@")}})
        self.assertEqual(self.errors({"A.xcstrings": ok}), [])
        wrong_type = catalog(**{"Week %lld": {"en": unit("Week %lld"), "de": unit("Woche %lld"),
                                              "zh-Hans": unit("第 %@ 周")}})
        self.assertIn("placeholders", self.errors({"A.xcstrings": wrong_type})[0])
        dropped = catalog(**{"Due: %@": {"en": unit("Due: %@"), "de": unit("Fällig: %@"), "zh-Hans": unit("到期")}})
        self.assertIn("placeholders", self.errors({"A.xcstrings": dropped})[0])

    def test_plural_forms_follow_the_language(self) -> None:
        good = catalog(**{"%lld tasks": {"en": plural(one="%lld task", other="%lld tasks"),
                                         "de": plural(one="%lld Aufgabe", other="%lld Aufgaben"),
                                         "zh-Hans": plural(zero="没有任务", other="%lld 个任务")}})
        self.assertEqual(self.errors({"A.xcstrings": good}), [])
        extra = catalog(**{"%lld tasks": {"en": plural(one="%lld task", other="%lld tasks"),
                                          "de": plural(one="%lld Aufgabe", other="%lld Aufgaben"),
                                          "zh-Hans": plural(one="%lld 个任务", other="%lld 个任务")}})
        self.assertIn("don't exist", self.errors({"A.xcstrings": extra})[0])
        config = {**CONFIG, "shipped": ["en", "ru"], "planned": []}
        missing = catalog(**{"%lld tasks": {"en": plural(one="%lld task", other="%lld tasks"),
                                            "ru": plural(one="%lld задача", other="%lld задачи")}})
        self.assertIn("['few', 'many'] are missing", self.errors({"A.xcstrings": missing}, config)[0])

    def test_shortcut_phrase_keeps_application_name(self) -> None:
        key = "Add a task in ${applicationName}"
        data = catalog(**{key: {"en": unit(key), "de": unit("Aufgabe in ${applicationName}"),
                                "zh-Hans": unit("添加任务")}})
        self.assertIn("tokens", self.errors({"A.xcstrings": data})[0])

    def test_state_must_be_translated(self) -> None:
        data = catalog(Done={"en": unit("Done"), "de": unit("Fertig"), "zh-Hans": unit("完成", "needs_review")})
        self.assertIn("needs_review", self.errors({"A.xcstrings": data})[0])

    def test_server_and_app_names_stay_distinct(self) -> None:
        for translation in ["打开 Dayline", "打开 OpenTodo 服务器", "打开 OpenTodo 并连接 OpenTodo 服务器"]:
            with self.subTest(translation=translation):
                data = catalog(Open={"en": unit("Open Dayline to connect to the OpenTodo server"),
                                     "de": unit("Öffne Dayline für die Verbindung zum OpenTodo-Server"),
                                     "zh-Hans": unit(translation)})
                self.assertIn("product names", self.errors({"A.xcstrings": data})[0])

    def test_empty_text_fails(self) -> None:
        data = catalog(Done={"en": unit("Done"), "de": unit("Fertig"), "zh-Hans": unit(" ")})
        self.assertIn("empty text", self.errors({"A.xcstrings": data})[0])

    def test_repository_catalogs_pass(self) -> None:
        self.assertEqual(coverage.main([]), 0)


class CatalogTextTests(unittest.TestCase):
    TEXT = '''{
  "sourceLanguage" : "en",
  "strings" : {
    "%lld tasks" : {
      "localizations" : {
        "de" : {
          "stringUnit" : {
            "state" : "translated",
            "value" : "%lld Aufgaben"
          }
        },
        "en" : {
          "stringUnit" : {
            "state" : "translated",
            "value" : "%lld tasks"
          }
        }
      }
    },
    "Done": {
      "localizations": {
        "en": {
          "stringUnit": {
            "state": "translated",
            "value": "Done"
          }
        }
      }
    }
  },
  "version" : "1.0"
}
'''

    def test_adds_language_without_touching_other_lines(self) -> None:
        text, missing = catalog_text.apply(self.TEXT, "zh-Hans", {"%lld tasks": {"other": "%lld 个任务"}, "Done": "完成"})
        self.assertEqual(missing, [])
        removed = [line for line in self.TEXT.splitlines() if line not in text.splitlines()]
        self.assertEqual(removed, [])
        data = json.loads(text)
        self.assertEqual(data["strings"]["Done"]["localizations"]["zh-Hans"], unit("完成"))
        self.assertEqual(data["strings"]["%lld tasks"]["localizations"]["zh-Hans"], plural(other="%lld 个任务"))
        self.assertIn('"zh-Hans": {', text)  # the plain style where the entry uses it
        self.assertIn('"zh-Hans" : {', text)

    def test_inserts_in_sorted_position(self) -> None:
        text, _ = catalog_text.apply(self.TEXT, "dk", {"Done": "Færdig"})
        keys = list(json.loads(text)["strings"]["Done"]["localizations"])
        self.assertEqual(keys, ["dk", "en"])

    def test_reports_unknown_keys(self) -> None:
        _, missing = catalog_text.apply(self.TEXT, "zh-Hans", {"Nope": "不"})
        self.assertEqual(missing, ["Nope"])


if __name__ == "__main__":
    unittest.main()
