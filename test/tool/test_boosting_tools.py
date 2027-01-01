"""Unit tests for tool/boosting corpus perturbation and split helpers."""

from __future__ import annotations

import random
import sys
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
BOOSTING_DIR = ROOT / "tool" / "boosting"
if str(BOOSTING_DIR) not in sys.path:
    sys.path.insert(0, str(BOOSTING_DIR))

import perturbations as pert  # noqa: E402


class PerturbationsTest(unittest.TestCase):
    def test_phonetic_substitution_differs_from_original(self) -> None:
        texts = [
            "Я помню чудное мгновенье, передо мной явилась ты",
            "Я помню чудное движенье, передо мной родилась ты",
            "Как мимолетное виденье, как гений чистой красоты",
            "Мой дядя самых честных правил, когда не в шутку занемог",
            "драгой залог рассчетливо правитель провидец",
        ]
        idx = pert.build_vocab_index(texts, "ru")
        rng = random.Random(42)
        res = pert.perturb_reference_phonetic(texts[0], "ru", idx, rng, max_edits=2)
        self.assertIsNotNone(res)
        assert res is not None
        self.assertEqual(res.error_type, "substitution_phonetic")
        self.assertNotEqual(res.text, texts[0])
        self.assertTrue(res.replacement_words)
        for orig, rep in zip(res.original_words, res.replacement_words):
            self.assertNotEqual(pert.normalize_key(orig), pert.normalize_key(rep))

    def test_preposition_mutation_changes_text(self) -> None:
        rng = random.Random(7)
        text_ru = "Мой дядя самых честных правил когда не в шутку занемог"
        res_ru = pert.perturb_reference_preposition(text_ru, "ru", rng, max_edits=2)
        self.assertIsNotNone(res_ru)
        assert res_ru is not None
        self.assertEqual(res_ru.error_type, "preposition_mutate")
        self.assertNotEqual(res_ru.text, text_ru)

        text_en = "I wandered lonely as a cloud that floats on high over vales"
        res_en = pert.perturb_reference_preposition(text_en, "en", rng, max_edits=2)
        self.assertIsNotNone(res_en)
        assert res_en is not None
        self.assertNotEqual(res_en.text, text_en)

    def test_tts_error_mutators_cover_all_kinds(self) -> None:
        texts = [
            "Two roads diverged in a yellow wood and sorry I could not travel both",
            "Two loads converged in a fellow hood and worried I would not unravel cloth",
        ]
        idx = pert.build_vocab_index(texts, "en")
        for kind in (
            "substitution_phonetic",
            "substitution_random",
            "preposition_delete",
            "word_skip",
            "stumble_restart",
        ):
            rng = random.Random(123)
            res = pert.mutate_spoken_tts_text(texts[0], "en", idx, rng, kind)
            self.assertIsNotNone(res, f"Failed mutator {kind}")
            assert res is not None
            self.assertEqual(res.error_type, kind)
            self.assertNotEqual(res.text, texts[0])


class SplitDisjointnessTest(unittest.TestCase):
    def test_group_split_helper_if_present(self) -> None:
        build_path = BOOSTING_DIR / "build_corpus.py"
        if not build_path.exists():
            self.skipTest("build_corpus.py not yet written")
        import build_corpus  # noqa: E402

        groups = [f"spk_{i}" for i in range(30)]
        mapping = build_corpus.assign_disjoint_splits(groups, seed=1)
        by_split: dict[str, set[str]] = {"train": set(), "val": set(), "test": set()}
        for g, sp in mapping.items():
            by_split[sp].add(g)
        self.assertEqual(len(mapping), 30)
        self.assertTrue(by_split["train"] and by_split["val"] and by_split["test"])
        self.assertTrue(by_split["train"].isdisjoint(by_split["val"]))
        self.assertTrue(by_split["train"].isdisjoint(by_split["test"]))
        self.assertTrue(by_split["val"].isdisjoint(by_split["test"]))

    def test_manifest_schema_validator(self) -> None:
        build_path = BOOSTING_DIR / "build_corpus.py"
        if not build_path.exists():
            self.skipTest("build_corpus.py not yet written")
        import build_corpus  # noqa: E402

        sample = {
            "clip_id": "en_human_0001",
            "language": "en",
            "layer": "human",
            "source": "librispeech",
            "group_id": "spk_42",
            "split": "train",
            "wav_path": "/tmp/foo.wav",
            "duration_s": 5.2,
            "reference_text": "Hello brave new world",
            "error_type": "clean",
            "perturbations": [],
        }
        build_corpus.validate_manifest_record(sample)


class ObjectiveTest(unittest.TestCase):
    def test_rare_word_acc_falls_back_to_tts_bucket(self) -> None:
        import optimize  # noqa: E402

        human = {
            "clean_word_acc": 0.96,
            "rare_expected": 0,
            "rare_word_acc": 0.0,
            "sub_hallucination_rate": 0.01,
            "prep_hallucination_rate": 0.0,
            "common_word_regression": -0.02,
        }
        tts_low = {"rare_expected": 50, "rare_word_acc": 0.80, "tts_err_targets": 20, "tts_err_hallucination_rate": 0.02}
        tts_high = {"rare_expected": 50, "rare_word_acc": 0.95, "tts_err_targets": 20, "tts_err_hallucination_rate": 0.02}

        feas_low, score_low = optimize.objective_from_bucket(
            human, max_sub_halluc=0.02, max_prep_halluc=0.02, max_common_reg=0.001, tts_bucket=tts_low
        )
        feas_high, score_high = optimize.objective_from_bucket(
            human, max_sub_halluc=0.02, max_prep_halluc=0.02, max_common_reg=0.001, tts_bucket=tts_high
        )
        self.assertTrue(feas_low)
        self.assertTrue(feas_high)
        self.assertGreater(score_high, score_low)
        self.assertAlmostEqual(score_high - score_low, 0.35 * (0.95 - 0.80), places=6)

        # Human rare_word_acc takes precedence when rare_expected > 0.
        human_with_rare = dict(human, rare_expected=10, rare_word_acc=0.90)
        _, score_h = optimize.objective_from_bucket(
            human_with_rare, max_sub_halluc=0.02, max_prep_halluc=0.02, max_common_reg=0.001, tts_bucket=tts_low
        )
        self.assertAlmostEqual(score_h - score_low, 0.35 * (0.90 - 0.80), places=6)

    def test_cap_violations_mark_infeasible_and_penalize(self) -> None:
        import optimize  # noqa: E402

        base = {
            "clean_word_acc": 0.97,
            "rare_expected": 0,
            "sub_hallucination_rate": 0.0,
            "prep_hallucination_rate": 0.0,
            "common_word_regression": 0.0,
        }
        tts_ok = {"rare_expected": 40, "rare_word_acc": 0.9, "tts_err_targets": 20, "tts_err_hallucination_rate": 0.0}
        ok_feas, ok_score = optimize.objective_from_bucket(
            base, max_sub_halluc=0.02, max_prep_halluc=0.02, max_common_reg=0.001, tts_bucket=tts_ok
        )
        self.assertTrue(ok_feas)

        for field, val in (
            ("sub_hallucination_rate", 0.05),
            ("prep_hallucination_rate", 0.05),
            ("common_word_regression", 0.02),
        ):
            bad = dict(base)
            bad[field] = val
            feas, score = optimize.objective_from_bucket(
                bad, max_sub_halluc=0.02, max_prep_halluc=0.02, max_common_reg=0.001, tts_bucket=tts_ok
            )
            self.assertFalse(feas, f"Expected infeasible for {field}={val}")
            self.assertLess(score, ok_score)

        tts_bad = dict(tts_ok, tts_err_hallucination_rate=0.10)
        feas, score = optimize.objective_from_bucket(
            base, max_sub_halluc=0.02, max_prep_halluc=0.02, max_common_reg=0.001, tts_bucket=tts_bad
        )
        self.assertFalse(feas)
        self.assertLess(score, ok_score)


if __name__ == "__main__":
    unittest.main()
