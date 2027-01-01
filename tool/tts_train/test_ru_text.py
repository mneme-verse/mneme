#!/usr/bin/env python3
"""Unit tests for slim Russian NeuTTS Mini 1 text utilities, benchmark JSONL, and C++ patch."""

from __future__ import annotations

import json
import os
import sys
import unittest
from pathlib import Path

SCRIPT_DIR = Path(__file__).resolve().parent
if str(SCRIPT_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPT_DIR))

from ru_text import (
    COMBINING_ACUTE,
    chunk_poem_for_tts,
    clean_ru_typography,
    convert_plus_stress_to_acute,
    normalize_ru_eval,
    normalize_ru_text,
    normalize_ru_train_stress_dropout,
    strip_stress_marks,
)


class _FakeRUNorm:
    """Minimal stand-in for `runorm.RUNorm` to test orchestration without downloading weights."""

    def __init__(self) -> None:
        self.calls: list[str] = []

    def norm(self, text: str) -> str:
        self.calls.append(text)
        return (
            text.replace("1829", "тысяча восемьсот двадцать девятого")
            .replace("5%", "пять процентов")
            .replace("15 450 ₽", "пятнадцать тысяч четыреста пятьдесят рублей")
        )


class TestRuText(unittest.TestCase):
    def test_plus_stress_to_acute(self) -> None:
        self.assertEqual(
            convert_plus_stress_to_acute("з+амок и зам+ок"),
            f"за{COMBINING_ACUTE}мок и замо{COMBINING_ACUTE}к",
        )
        self.assertEqual(convert_plus_stress_to_acute("+очень"), f"о{COMBINING_ACUTE}чень")
        self.assertEqual(convert_plus_stress_to_acute("2+2"), "2+2")
        self.assertEqual(convert_plus_stress_to_acute("A+B"), "A+B")

    def test_strip_stress_preserves_yo(self) -> None:
        stressed = f"замо{COMBINING_ACUTE}к и зелёные ёлки"
        self.assertEqual(strip_stress_marks(stressed), "замок и зелёные ёлки")
        self.assertEqual(strip_stress_marks("пр+ивет ёжик"), "привет ёжик")

    def test_clean_ru_typography(self) -> None:
        raw = "«Моро́з и со́лнце» —\nдень чуде́сный!"
        out = clean_ru_typography(raw, newline_pause=", ")
        self.assertNotIn("«", out)
        self.assertNotIn("»", out)
        self.assertNotIn("\n", out)
        self.assertIn(f"Моро{COMBINING_ACUTE}з", out)

    def test_normalize_with_runorm_and_stress_preservation(self) -> None:
        fake = _FakeRUNorm()
        raw = "«Моро́з и со́лнце» —\nдень чуде́сный! (1829)"
        out = normalize_ru_eval(raw, normalizer=fake)
        # RUNorm was invoked with bare text (no combining acute breaking word boundaries).
        self.assertEqual(len(fake.calls), 1)
        self.assertNotIn(COMBINING_ACUTE, fake.calls[0])
        self.assertIn("тысяча восемьсот двадцать девятого", out)
        # Explicit stress marks were restored onto the matching Russian words.
        self.assertIn(f"Моро{COMBINING_ACUTE}з", out)
        self.assertIn(f"со{COMBINING_ACUTE}лнце", out)
        self.assertIn(f"чуде{COMBINING_ACUTE}сный", out)

    def test_normalize_skips_runorm_for_pure_stressed_poetry(self) -> None:
        fake = _FakeRUNorm()
        stanza = f"Стари{COMBINING_ACUTE}нный за{COMBINING_ACUTE}мок стоя{COMBINING_ACUTE}л, а замо{COMBINING_ACUTE}к заржаве{COMBINING_ACUTE}л."
        out = normalize_ru_eval(stanza, normalizer=fake)
        self.assertEqual(fake.calls, [])
        self.assertEqual(out, stanza)

    def test_homograph_stress_restored_per_occurrence_with_digits(self) -> None:
        fake = _FakeRUNorm()
        text = f"За{COMBINING_ACUTE}мок и замо{COMBINING_ACUTE}к, 5%."
        out = normalize_ru_text(text, normalizer=fake)
        self.assertIn(f"За{COMBINING_ACUTE}мок", out)
        self.assertIn(f"замо{COMBINING_ACUTE}к", out)
        self.assertIn("пять процентов", out)

    def test_stress_dropout_word_count_invariant(self) -> None:
        sample = f"Стари{COMBINING_ACUTE}нный за{COMBINING_ACUTE}мок стоя{COMBINING_ACUTE}л на холме{COMBINING_ACUTE}, а ёлка зеленела."
        old_keep = os.environ.get("MNEME_STRESS_KEEP_PROB")
        old_partial = os.environ.get("MNEME_STRESS_PARTIAL_PROB")
        try:
            os.environ.pop("MNEME_STRESS_PARTIAL_PROB", None)
            os.environ["MNEME_STRESS_KEEP_PROB"] = "0.0"
            dropped = normalize_ru_train_stress_dropout(sample)
            self.assertNotIn(COMBINING_ACUTE, dropped)
            self.assertIn("ёлка", dropped)
            self.assertEqual(len(dropped.split()), len(sample.split()))

            os.environ["MNEME_STRESS_KEEP_PROB"] = "1.0"
            kept = normalize_ru_train_stress_dropout(sample)
            self.assertEqual(kept, sample)
            self.assertEqual(len(kept.split()), len(sample.split()))
        finally:
            if old_keep is None:
                os.environ.pop("MNEME_STRESS_KEEP_PROB", None)
            else:
                os.environ["MNEME_STRESS_KEEP_PROB"] = old_keep
            if old_partial is None:
                os.environ.pop("MNEME_STRESS_PARTIAL_PROB", None)
            else:
                os.environ["MNEME_STRESS_PARTIAL_PROB"] = old_partial

    def test_stress_dropout_partial_mode(self) -> None:
        import random

        sample = (
            f"Стари{COMBINING_ACUTE}нный за{COMBINING_ACUTE}мок стоя{COMBINING_ACUTE}л "
            f"на высо{COMBINING_ACUTE}ком холме{COMBINING_ACUTE}, а ёлка зелене{COMBINING_ACUTE}ла."
        )
        total_stressed = sum(1 for tok in sample.split() if COMBINING_ACUTE in tok)
        old_keep = os.environ.get("MNEME_STRESS_KEEP_PROB")
        old_partial = os.environ.get("MNEME_STRESS_PARTIAL_PROB")
        rng_state = random.getstate()
        try:
            random.seed(7)
            os.environ["MNEME_STRESS_KEEP_PROB"] = "0.0"
            os.environ["MNEME_STRESS_PARTIAL_PROB"] = "1.0"
            for _ in range(50):
                out = normalize_ru_train_stress_dropout(sample)
                kept_stressed = sum(1 for tok in out.split() if COMBINING_ACUTE in tok)
                self.assertGreater(kept_stressed, 0)
                self.assertLess(kept_stressed, total_stressed)
                self.assertIn("ёлка", out)
                self.assertEqual(len(out.split()), len(sample.split()))
        finally:
            random.setstate(rng_state)
            if old_keep is None:
                os.environ.pop("MNEME_STRESS_KEEP_PROB", None)
            else:
                os.environ["MNEME_STRESS_KEEP_PROB"] = old_keep
            if old_partial is None:
                os.environ.pop("MNEME_STRESS_PARTIAL_PROB", None)
            else:
                os.environ["MNEME_STRESS_PARTIAL_PROB"] = old_partial

    def test_stress_dropout_default_90_5_5_distribution(self) -> None:
        import random

        sample = (
            f"Стари{COMBINING_ACUTE}нный за{COMBINING_ACUTE}мок стоя{COMBINING_ACUTE}л "
            f"на высо{COMBINING_ACUTE}ком холме{COMBINING_ACUTE}, а ёлка зелене{COMBINING_ACUTE}ла."
        )
        plain = strip_stress_marks(sample)
        old_keep = os.environ.get("MNEME_STRESS_KEEP_PROB")
        old_partial = os.environ.get("MNEME_STRESS_PARTIAL_PROB")
        rng_state = random.getstate()
        try:
            random.seed(12345)
            os.environ.pop("MNEME_STRESS_KEEP_PROB", None)
            os.environ.pop("MNEME_STRESS_PARTIAL_PROB", None)
            counts = {"full": 0, "partial": 0, "plain": 0}
            for _ in range(400):
                out = normalize_ru_train_stress_dropout(sample)
                self.assertIn("ёлка", out)
                self.assertEqual(len(out.split()), len(sample.split()))
                if out == sample:
                    counts["full"] += 1
                elif out == plain:
                    counts["plain"] += 1
                else:
                    counts["partial"] += 1
            self.assertGreaterEqual(counts["full"], 320)
            self.assertGreaterEqual(counts["partial"], 5)
            self.assertGreaterEqual(counts["plain"], 5)
        finally:
            random.setstate(rng_state)
            if old_keep is None:
                os.environ.pop("MNEME_STRESS_KEEP_PROB", None)
            else:
                os.environ["MNEME_STRESS_KEEP_PROB"] = old_keep
            if old_partial is None:
                os.environ.pop("MNEME_STRESS_PARTIAL_PROB", None)
            else:
                os.environ["MNEME_STRESS_PARTIAL_PROB"] = old_partial

    def test_chunk_poem_for_tts(self) -> None:
        poem = (
            "Мороз и солнце; день чудесный!\n"
            "Ещё ты дремлешь, друг прелестный —\n"
            "Пора, красавица, проснись:\n"
            "Открой сомкнуты негой взоры\n\n"
            "Навстречу северной Авроры,\n"
            "Звездою севера явись!"
        )
        chunks = chunk_poem_for_tts(poem, max_lines=4, max_words=32)
        self.assertEqual(len(chunks), 2)
        self.assertEqual(chunks[0]["chunk_index"], 0)
        self.assertEqual(chunks[0]["word_map"][0], {"line": 0, "word": 0, "orig": "Мороз"})
        self.assertEqual(chunks[1]["word_map"][0], {"line": 5, "word": 0, "orig": "Навстречу"})
        self.assertNotIn("\n", chunks[0]["text_tts"])

    def test_get_runorm_disables_global_ort_pool(self) -> None:
        import types
        from unittest import mock

        import ru_text

        calls: list[dict] = []

        class _StubRUNorm:
            def __init__(self, **kwargs):
                calls.append(kwargs)

            def norm(self, text: str) -> str:
                return text

        fake_mod = types.ModuleType("runorm")
        fake_mod.RUNorm = _StubRUNorm

        old_cache = dict(ru_text._RUNORM_CACHE)
        try:
            ru_text._RUNORM_CACHE.clear()
            with mock.patch.dict(sys.modules, {"runorm": fake_mod}):
                inst = ru_text.get_runorm("base")
                self.assertIsNotNone(inst)
                self.assertEqual(len(calls), 1)
                self.assertEqual(calls[0]["model"], "base")
                self.assertIs(calls[0]["ort_pool"], False)
        finally:
            ru_text._RUNORM_CACHE.clear()
            ru_text._RUNORM_CACHE.update(old_cache)

    def test_romanize_ru_for_mms_fa_caches_across_stress_and_case(self) -> None:
        from unittest import mock

        import ru_text

        seen: list[str] = []

        class _StubUroman:
            def romanize_string(self, s: str) -> str:
                seen.append(s)
                return "zamok" if s == "замок" else "yolka"

        ru_text._romanize_bare_lower.cache_clear()
        with mock.patch.object(ru_text, "_get_uroman", return_value=_StubUroman()):
            self.assertEqual(ru_text.romanize_ru_for_mms_fa("За́мок"), "zamok")
            self.assertEqual(ru_text.romanize_ru_for_mms_fa("замо́к"), "zamok")
            self.assertEqual(ru_text.romanize_ru_for_mms_fa("ЗАМОК"), "zamok")
            self.assertEqual(seen, ["замок"])

        # Fallback Cyrillic table when uroman is unavailable.
        ru_text._romanize_bare_lower.cache_clear()
        with mock.patch.object(ru_text, "_get_uroman", return_value=None):
            self.assertEqual(ru_text.romanize_ru_for_mms_fa("Щу́ка!"), "shchuka")
            self.assertEqual(ru_text.romanize_ru_for_mms_fa("Ёлка"), "yolka")
            self.assertEqual(ru_text.romanize_ru_for_mms_fa("..."), "")
        ru_text._romanize_bare_lower.cache_clear()


class TestArtifactsAndPatch(unittest.TestCase):
    def test_benchmark_jsonl_schema(self) -> None:
        bench_path = SCRIPT_DIR / "benchmarks" / "ru_poetry_prompts.jsonl"
        self.assertTrue(bench_path.is_file())
        lines = [ln for ln in bench_path.read_text(encoding="utf-8").splitlines() if ln.strip()]
        self.assertGreaterEqual(len(lines), 50)
        cats: dict[str, int] = {}
        ids: set[str] = set()
        for ln in lines:
            obj = json.loads(ln)
            self.assertIn("id", obj)
            self.assertIn("category", obj)
            self.assertIn("text", obj)
            self.assertNotIn(obj["id"], ids)
            ids.add(obj["id"])
            cats[obj["category"]] = cats.get(obj["category"], 0) + 1
        self.assertEqual(cats.get("stanza"), 20)
        self.assertEqual(cats.get("short_hint"), 15)
        self.assertEqual(cats.get("homograph_stressed"), 15)
        self.assertEqual(cats.get("homograph_unstressed"), 10)

    def test_patch_structure_and_hunk_counts(self) -> None:
        patch_path = SCRIPT_DIR / "patches" / "russian_normaliser.patch"
        text = patch_path.read_text(encoding="utf-8")
        for expected in (
            "runtime/cmake/normaliser.cmake",
            "runtime/src/neutts.cpp",
            "runtime/src/runtime/text/src/light/languages.def",
            "runtime/src/runtime/text/include/normaliser/russian/normalise.h",
            "runtime/src/runtime/text/src/russian/normalise.cpp",
            "MakeRussianNormaliser",
            "AcronymScript::kCyrillic",
            "\\u0301",
        ):
            self.assertIn(expected, text)

        lines = text.splitlines()
        i = 0
        hunks = 0
        while i < len(lines):
            if lines[i].startswith("@@ "):
                hunks += 1
                header = lines[i]
                parts = header.split()
                old_count = int(parts[1].split(",")[1]) if "," in parts[1] else 1
                new_count = int(parts[2].split(",")[1]) if "," in parts[2] else 1
                old_seen = 0
                new_seen = 0
                j = i + 1
                while j < len(lines) and not lines[j].startswith(("@@ ", "diff --git ")):
                    p = lines[j][:1]
                    if p == " ":
                        old_seen += 1
                        new_seen += 1
                    elif p == "-":
                        old_seen += 1
                    elif p == "+":
                        new_seen += 1
                    j += 1
                self.assertEqual(old_seen, old_count, f"Bad old count in hunk: {header}")
                self.assertEqual(new_seen, new_count, f"Bad new count in hunk: {header}")
                i = j
            else:
                i += 1
        self.assertGreaterEqual(hunks, 7)


class TestSelectPoetryRefs(unittest.TestCase):
    def test_select_refs_prefers_declarative_poem_and_ranks_librivox(self) -> None:
        import select_poetry_refs as spr

        rows = [
            # Dialogs speaker dima: question vs declarative neutral vs declarative poem
            {
                "id": "d1",
                "source": "dialogs",
                "speaker_id": "dialogs_dima",
                "gender": "male",
                "emotion": "neutral",
                "audio_path": "/fake/d1.flac",
                "text": f"А каки{COMBINING_ACUTE}е зи{COMBINING_ACUTE}мние ви{COMBINING_ACUTE}ды спо{COMBINING_ACUTE}рта тебе{COMBINING_ACUTE} нра{COMBINING_ACUTE}вятся?",
                "duration_s": 6.2,
                "snr_proxy_db": 40.0,
            },
            {
                "id": "d2",
                "source": "dialogs",
                "speaker_id": "dialogs_dima",
                "gender": "male",
                "emotion": "poem",
                "audio_path": "/fake/d2.flac",
                "text": f"Ти{COMBINING_ACUTE}хо све{COMBINING_ACUTE}тит луна{COMBINING_ACUTE} над спя{COMBINING_ACUTE}щим ле{COMBINING_ACUTE}сом в ночи{COMBINING_ACUTE}.",
                "duration_s": 6.0,
                "snr_proxy_db": 32.0,
            },
            {
                "id": "d3",
                "source": "dialogs",
                "speaker_id": "dialogs_dima",
                "gender": "male",
                "emotion": "neutral",
                "audio_path": "/fake/d3.flac",
                "text": f"Сего{COMBINING_ACUTE}дня о{COMBINING_ACUTE}чень споко{COMBINING_ACUTE}йный ве{COMBINING_ACUTE}чер в го{COMBINING_ACUTE}роде.",
                "duration_s": 6.1,
                "snr_proxy_db": 35.0,
            },
        ]
        # Add two LibriVox poetry readers (male high SNR with 25 clips, female with 25 clips)
        for i in range(25):
            rows.append(
                {
                    "id": f"lm_{i}",
                    "source": "librivox_poetry",
                    "speaker_id": "lvp_male_top",
                    "gender": "male",
                    "audio_path": f"/fake/lm_{i}.flac",
                    "text": f"Беле{COMBINING_ACUTE}ет па{COMBINING_ACUTE}рус одино{COMBINING_ACUTE}кой в тума{COMBINING_ACUTE}не мо{COMBINING_ACUTE}ря голубо{COMBINING_ACUTE}м.",
                    "duration_s": 6.3,
                    "snr_proxy_db": 34.0,
                }
            )
            rows.append(
                {
                    "id": f"lf_{i}",
                    "source": "librivox_poetry",
                    "speaker_id": "lvp_female_top",
                    "gender": "female",
                    "audio_path": f"/fake/lf_{i}.flac",
                    "text": f"Сквозь волни{COMBINING_ACUTE}стые тума{COMBINING_ACUTE}ны пробира{COMBINING_ACUTE}ется луна{COMBINING_ACUTE} над по{COMBINING_ACUTE}лем.",
                    "duration_s": 5.9,
                    "snr_proxy_db": 33.0,
                }
            )

        selected = spr.select_refs_from_rows(
            rows,
            min_lvp_clips=20,
            lvp_male=1,
            lvp_female=1,
            check_files=False,
        )
        by_id = {r["ref_id"]: r for r in selected}
        self.assertEqual(by_id["dialogs_dima_ref"]["audio_path"], "/fake/d2.flac")
        self.assertEqual(by_id["dialogs_dima_ref"]["emotion"], "poem")
        self.assertIn("poetry_male_1_ref", by_id)
        self.assertEqual(by_id["poetry_male_1_ref"]["orig_speaker_id"], "lvp_male_top")
        self.assertIn("poetry_female_1_ref", by_id)
        self.assertEqual(by_id["poetry_female_1_ref"]["orig_speaker_id"], "lvp_female_top")

    def test_cleaned_manifest_enriches_from_cache_and_duration_fallback(self) -> None:
        import json
        import tempfile
        import select_poetry_refs as spr

        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            cache_dir = root / "cache"
            cache_dir.mkdir()
            manifest_path = root / "train.jsonl"

            # Cleaned train.jsonl rows have NO duration_s or emotion (stripped by _clean_row).
            cleaned_rows = [
                {
                    "id": "d_poem",
                    "source": "dialogs",
                    "speaker_id": "dialogs_sveta",
                    "gender": "female",
                    "audio_path": "/fake/d_poem.flac",
                    "text": f"Ти{COMBINING_ACUTE}хо све{COMBINING_ACUTE}тит луна{COMBINING_ACUTE} над спя{COMBINING_ACUTE}щим ле{COMBINING_ACUTE}сом в ночи{COMBINING_ACUTE}.",
                    "snr_proxy_db": 33.0,
                },
                {
                    "id": "d_fallback",
                    "source": "dialogs",
                    "speaker_id": "dialogs_masha",
                    "gender": "female",
                    "audio_path": "/fake/d_fallback.flac",
                    "text": f"Вечере{COMBINING_ACUTE}ет над ти{COMBINING_ACUTE}хою реко{COMBINING_ACUTE}й в ста{COMBINING_ACUTE}ром са{COMBINING_ACUTE}ду.",
                    "snr_proxy_db": 31.0,
                },
            ]
            manifest_path.write_text("\n".join(json.dumps(r) for r in cleaned_rows) + "\n", encoding="utf-8")
            # Cache only has d_poem (not d_fallback) so both code paths are exercised.
            (cache_dir / "dialogs.jsonl").write_text(
                json.dumps({"id": "d_poem", "duration_s": 6.1, "emotion": "poem"}) + "\n",
                encoding="utf-8",
            )

            cache_meta = spr.load_cache_metadata(manifest_path)
            enriched = spr.enrich_rows_from_cache(cleaned_rows, cache_meta)
            selected = spr.select_refs_from_rows(
                enriched,
                lvp_male=0,
                lvp_female=0,
                check_files=False,
                duration_fn=lambda p: 5.8 if p.endswith("d_fallback.flac") else 0.0,
            )
            by_id = {r["ref_id"]: r for r in selected}
            self.assertEqual(by_id["dialogs_sveta_ref"]["emotion"], "poem")
            self.assertAlmostEqual(by_id["dialogs_sveta_ref"]["duration_s"], 6.1)
            self.assertAlmostEqual(by_id["dialogs_masha_ref"]["duration_s"], 5.8)


if __name__ == "__main__":
    unittest.main()
