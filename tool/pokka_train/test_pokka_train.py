#!/usr/bin/env python3
"""Unit tests for `tool/pokka_train/` (stdlib `unittest`, CPU-only)."""

from __future__ import annotations

import collections
import importlib.util
import json
import random
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

SCRIPT_DIR = Path(__file__).resolve().parent
if str(SCRIPT_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPT_DIR))

from eval_pokka_ru import (  # noqa: E402
    edit_distance,
    fold_for_wer,
    is_gender_flip,
    split_poem_chunks,
)
from pokka_ru_data import (  # noqa: E402
    ACUTE,
    MIMI_LATENT_DIM,
    EncodedClipMeta,
    MimiShardStore,
    MimiShardWriter,
    SourceBalancedSpeakerSampler,
    apply_ru_stress_policy,
    build_voice_clips_npz,
    collate_pokka_batch,
    filter_manifest_records,
    make_voice_prefix_samples,
    normalize_ru_for_pokka,
    select_top_poetry_speakers,
    select_voice_prompt_crop,
    strip_stress_marks,
)
from train_pokka_ru import cosine_lr, parse_source_weights  # noqa: E402

HAS_NUMPY = importlib.util.find_spec("numpy") is not None
HAS_SAFETENSORS = importlib.util.find_spec("safetensors") is not None


class TestPokkaRuPurePython(unittest.TestCase):
    def test_normalize_ru_for_pokka_preserves_valid_stress_and_drops_stray_acutes(self):
        raw = "  Моро\u0301з\u00a0и   со\u0301лнце; день\u0301 чуде\u0301сный!\r\nЕщё\u0301  ты дре\u0301млешь  "
        norm = normalize_ru_for_pokka(raw)
        self.assertIn("Моро\u0301з", norm)
        self.assertIn("со\u0301лнце", norm)
        self.assertNotIn("день\u0301", norm)  # consonant + acute stripped
        self.assertNotIn("Ещё\u0301", norm)  # ё + acute stripped (ё already stressed)
        self.assertIn("Ещё", norm)
        self.assertNotIn("\r", norm)
        self.assertNotIn("\u00a0", norm)

    def test_apply_ru_stress_policy_85_10_5_distribution(self):
        text = "У лукомо\u0301рья дуб зелёный; Злата\u0301я цепь на ду\u0301бе том"
        rng = random.Random(123)
        counts: collections.Counter[str] = collections.Counter()
        for _ in range(2000):
            out, mode = apply_ru_stress_policy(text, rng, full_prob=0.85, partial_prob=0.10)
            counts[mode] += 1
            if mode == "full":
                self.assertEqual(out, text)
            elif mode == "plain":
                self.assertNotIn(ACUTE, out)
                self.assertIn("зелёный", out)
            else:
                self.assertEqual(strip_stress_marks(out), strip_stress_marks(text))

        self.assertGreaterEqual(counts["full"] / 2000, 0.80)
        self.assertLessEqual(counts["full"] / 2000, 0.90)
        self.assertGreaterEqual(counts["partial"] / 2000, 0.07)
        self.assertLessEqual(counts["partial"] / 2000, 0.14)
        self.assertGreaterEqual(counts["plain"] / 2000, 0.02)
        self.assertLessEqual(counts["plain"] / 2000, 0.08)

    def test_filter_manifest_records_pure_permissive(self):
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            wav = tmp / "clip.flac"
            wav.write_bytes(b"dummy")
            manifest = tmp / "train.jsonl"
            rows = [
                {
                    "clip_id": "lv1",
                    "source": "librivox_poetry",
                    "speaker_id": "s1",
                    "gender": "male",
                    "duration_s": 5.0,
                    "text": "Моро\u0301з и со\u0301лнце",
                    "audio_path": str(wav),
                },
                {
                    "clip_id": "lv1",
                    "source": "librivox_poetry",
                    "speaker_id": "s1",
                    "gender": "male",
                    "duration_s": 5.0,
                    "text": "Дубликат",
                    "audio_path": str(wav),
                },
                {
                    "clip_id": "dlg1",
                    "source": "dialogs",
                    "speaker_id": "d1",
                    "gender": "male",
                    "duration_s": 4.0,
                    "text": "Приве\u0301т",
                    "audio_path": str(wav),
                },
                {
                    "clip_id": "short1",
                    "source": "ruls",
                    "speaker_id": "r1",
                    "gender": "female",
                    "duration_s": 0.8,
                    "text": "Да",
                    "audio_path": str(wav),
                },
                {
                    "id": "ruls1",
                    "source": "ruls",
                    "speaker_id": "r1",
                    "gender": "female",
                    "text": "Беле\u0301ет па\u0301рус одино\u0301кий",
                    "audio_path": str(wav),
                    "snr_proxy_db": 28.4,
                },
            ]
            manifest.write_text(
                "\n".join(json.dumps(r, ensure_ascii=False) for r in rows), encoding="utf-8"
            )

            kept, stats = filter_manifest_records(manifest)
            self.assertEqual([k["clip_key"] for k in kept], ["lv1", "ruls1"])
            self.assertIsNone(kept[1]["duration_s"])
            self.assertEqual(stats["skip_source"], 1)
            self.assertEqual(stats["skip_dup"], 1)
            self.assertEqual(stats["skip_duration"], 1)

    def test_source_balanced_sampler_shares_and_cross_clip_pairing(self):
        clips: list[EncodedClipMeta] = []
        specs = [
            ("librivox_poetry", "lv_m1", "male", 10),
            ("ruls", "ruls_f1", "female", 30),
            ("common_voice", "cv_m1", "male", 20),
        ]
        cid = 0
        for src, spk, gender, n in specs:
            for _ in range(n):
                clips.append(
                    EncodedClipMeta(
                        clip_key=f"k{cid}",
                        speaker_id=spk,
                        source=src,
                        gender=gender,
                        text="Моро\u0301з и со\u0301лнце",
                        duration_s=4.0,
                        shard_id=0,
                        local_idx=cid,
                        n_frames=50,
                        voice_frames=35,
                    )
                )
                cid += 1

        sampler = SourceBalancedSpeakerSampler(
            clips,
            source_weights={"librivox_poetry": 0.45, "ruls": 0.30, "common_voice": 0.25},
        )
        rng = random.Random(99)
        src_counts: collections.Counter[str] = collections.Counter()
        for _ in range(2000):
            tgt_idx, vp_idx = sampler.sample_pair(rng)
            self.assertNotEqual(tgt_idx, vp_idx)
            self.assertEqual(clips[tgt_idx].speaker_id, clips[vp_idx].speaker_id)
            src_counts[clips[tgt_idx].source] += 1

        self.assertGreaterEqual(src_counts["librivox_poetry"] / 2000, 0.40)
        self.assertLessEqual(src_counts["librivox_poetry"] / 2000, 0.50)
        self.assertGreaterEqual(src_counts["ruls"] / 2000, 0.25)
        self.assertLessEqual(src_counts["ruls"] / 2000, 0.35)
        self.assertGreaterEqual(src_counts["common_voice"] / 2000, 0.20)
        self.assertLessEqual(src_counts["common_voice"] / 2000, 0.30)

    def test_train_and_eval_helpers(self):
        self.assertLess(cosine_lr(0, total_steps=1000, warmup_steps=100, lr=1e-4, min_lr=1e-5), 1e-4)
        self.assertAlmostEqual(
            cosine_lr(100, total_steps=1000, warmup_steps=100, lr=1e-4, min_lr=1e-5), 1e-4
        )
        self.assertAlmostEqual(
            cosine_lr(1000, total_steps=1000, warmup_steps=100, lr=1e-4, min_lr=1e-5), 1e-5
        )
        self.assertEqual(
            parse_source_weights("librivox_poetry=0.5,ruls=0.3,common_voice=0.2"),
            {"librivox_poetry": 0.5, "ruls": 0.3, "common_voice": 0.2},
        )

        self.assertEqual(fold_for_wer("Ещё за́мок — замо́к!"), "еще замок замок")
        self.assertEqual(edit_distance(["а", "б", "в"], ["а", "г", "в"]), 1)
        self.assertTrue(is_gender_flip("male", 220.0))
        self.assertFalse(is_gender_flip("male", 130.0))
        self.assertTrue(is_gender_flip("female", 110.0))
        self.assertFalse(is_gender_flip("female", 210.0))

        long_poem = "\n".join(
            [f"Строка номер {i} с достаточно длинным текстом стихотворения." for i in range(10)]
        )
        chunks = split_poem_chunks(long_poem, max_chars=180)
        self.assertGreaterEqual(len(chunks), 3)
        self.assertTrue(all(len(c) <= 180 for c in chunks))

    def test_run_pokka_shell_syntax_and_patch_present(self):
        sh = SCRIPT_DIR / "run_pokka.sh"
        res = subprocess.run(["bash", "-n", str(sh)], capture_output=True, text=True, check=False)
        self.assertEqual(res.returncode, 0, res.stderr)

        patch = SCRIPT_DIR / "patches" / "pokka_ru_explicit_stress.patch"
        txt = patch.read_text(encoding="utf-8")
        self.assertIn("rust/pokka-core/src/frontend.rs", txt)
        self.assertIn("token_to_id(&stressed_vowel)", txt)
        self.assertIn("push_span(", txt)


@unittest.skipUnless(HAS_NUMPY, "numpy not installed")
class TestPokkaRuNumpy(unittest.TestCase):
    def test_collate_pokka_batch_always_has_eos_tail_frame(self):
        import numpy as np

        l1 = np.ones((20, MIMI_LATENT_DIM), dtype=np.float16)
        l2 = np.ones((35, MIMI_LATENT_DIM), dtype=np.float16)
        v1 = np.ones((25, MIMI_LATENT_DIM), dtype=np.float16)
        v2 = np.ones((40, MIMI_LATENT_DIM), dtype=np.float16)

        lat, mask, voice, vc, toks = collate_pokka_batch(
            [l1, l2], [v1, v2], [[1, 2, 3], [4, 5]]
        )
        self.assertEqual(lat.shape, (2, 36, MIMI_LATENT_DIM))
        self.assertEqual(mask.shape, (2, 36))
        self.assertTrue(bool(mask[0, 19]))
        self.assertFalse(bool(mask[0, 20]))
        self.assertTrue(bool(mask[1, 34]))
        self.assertFalse(bool(mask[1, 35]))
        self.assertEqual(voice.shape, (2, 40, MIMI_LATENT_DIM))
        self.assertEqual(list(vc), [25, 40])
        self.assertEqual([len(t) for t in toks], [3, 2])

    def test_voice_prefix_and_crop_bounds(self):
        import numpy as np

        wave = np.zeros((24000 * 8,), dtype=np.float32)
        pref = make_voice_prefix_samples(wave, "clip_abc")
        self.assertGreaterEqual(len(pref), 24000 * 2)
        self.assertLessEqual(len(pref), 24000 * 5)

        vlat = np.ones((70, MIMI_LATENT_DIM), dtype=np.float32)
        crop = select_voice_prompt_crop(vlat, random.Random(1), min_frames=25, max_frames=62)
        self.assertGreaterEqual(crop.shape[0], 25)
        self.assertLessEqual(crop.shape[0], 62)

    @unittest.skipUnless(HAS_SAFETENSORS, "safetensors not installed")
    def test_mimi_shard_roundtrip_resume_and_voice_npz(self):
        import numpy as np

        rng = np.random.default_rng(7)
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            shard_dir = tmp / "shards"
            w1 = MimiShardWriter(shard_dir, max_clips_per_shard=2)
            w1.codec_hash = "abc123"
            lat0 = rng.standard_normal((68, MIMI_LATENT_DIM)).astype(np.float32)
            voc0 = rng.standard_normal((30, MIMI_LATENT_DIM)).astype(np.float32)
            w1.add(
                {
                    "clip_key": "c0",
                    "speaker_id": "lv_m_top",
                    "source": "librivox_poetry",
                    "gender": "male",
                    "text": "Раз",
                    "duration_s": 5.5,
                },
                lat0,
                voc0,
            )
            for i in range(1, 22):
                w1.add(
                    {
                        "clip_key": f"c{i}",
                        "speaker_id": "lv_m_top",
                        "source": "librivox_poetry",
                        "gender": "male",
                        "text": "Я по\u0301мню чу\u0301дное мгнове\u0301нье",
                        "duration_s": 4.2,
                    },
                    rng.standard_normal((52, MIMI_LATENT_DIM)).astype(np.float32),
                    rng.standard_normal((35, MIMI_LATENT_DIM)).astype(np.float32),
                )
            w1.flush()

            # Incremental resume skips existing keys.
            w2 = MimiShardWriter(shard_dir, max_clips_per_shard=2)
            self.assertTrue(w2.has_clip("c0"))
            self.assertFalse(w2.has_clip("c_new"))

            store = MimiShardStore(shard_dir, preload_ram=True)
            self.assertEqual(len(store), 22)
            np.testing.assert_allclose(store.get_latent(0), lat0.astype(np.float16), rtol=1e-3, atol=1e-3)

            picks = select_top_poetry_speakers(store, min_clips=20, per_gender=1)
            self.assertEqual([p["speaker_id"] for p in picks], ["lv_m_top"])

            npz_path = tmp / "voices" / "ru_poetry_m1.npz"
            info = build_voice_clips_npz(
                store,
                "lv_m_top",
                lambda txt: [10, 20, len(txt)],
                npz_path,
                max_clips=12,
            )
            self.assertEqual(info["n_clips"], 12)
            self.assertEqual(info["voice_init_frames"], 62)
            data = np.load(npz_path)
            self.assertEqual(data["voice_init"].shape, (62, MIMI_LATENT_DIM))
            self.assertEqual(int(data["n_clips"]), 12)


if __name__ == "__main__":
    unittest.main()
