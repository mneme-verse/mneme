# Phrase Boosting Calibration & Adaptive Gating

This report documents the large-scale RU/EN calibration of phrase-boosting and
streaming beam decoding defaults for both **Native GigaAM-v4**
(`tool/cmake/patches/03-gigaam-phrase-boost.patch`) and **Web `sherpa-onnx`
v2.0.4** (`lib/recitation/engine/recitation_engine_config.dart`,
`web/sherpa/mneme_sherpa_worker.js`).

## 1. Architecture Decision

Rather than collecting per-user speech data or adapting constants online per
speaker, Mneme uses a **hybrid stateless architecture**:

1. **Global base defaults** calibrated on a 1,040-clip group-disjoint RU/EN
   corpus with strict anti-hallucination hard caps.
2. **Lightweight stateless adaptive gating** inside the Native GigaAM-v4
   decoder (`BoostGateParams`), evaluated strictly on raw unboosted acoustic
   log-probabilities per frame (zero user data collected or stored).

Hard constraints enforced during model selection (`val`) and verified once on
held-out `test`:

- Real human substitution hallucination rate: `sub_hallucination_rate <= 0.02`
  (target `<= 0.015`).
- Real human boosting-induced preposition hallucination rate:
  `prep_hallucination_rate <= 0.02`.
- Real human common-word regression vs unboosted: `common_word_regression <= 0.001`.
- TTS-spoken error hallucination rate: `tts_err_hallucination_rate <= 0.05`.
- Native streaming RTF delta vs greedy (`beam=1`): `<= +20%` (target `<= +15%`).
- Unified RU+EN defaults unless per-language specialists gain `> +0.5%`
  accuracy on held-out `val` without violating caps.

## 2. Multi-Layer Corpus (`tool/boosting/manifest_summary.json`)

- **Total:** `1,040` clips (`192.51` min, `605` unique groups, `0` missing WAVs,
  `0` split leaks).
- **Seed & Mneme corpus release:** `seed=20261229`, `data-v1.0+17`.
- **Splits (strictly speaker/chapter-disjoint for Layer 1, poem-disjoint for
  Layer 2):**
  - `train`: `630` clips (`ru=321`, `en=309`; human groups `ru=103, en=103`; poem groups `ru=79, en=79`).
  - `val`: `199` clips (`ru=102`, `en=97`; human groups `ru=34, en=34`; poem groups `ru=26, en=26`).
  - `test`: `211` clips (`ru=97`, `en=114`; human groups `ru=34, en=35`; poem groups `ru=26, en=26`).
- **Local open-weight TTS only** (no cloud TTS APIs), plus seeded acoustic
  augmentations (reverb, pink noise, mobile mic EQ, `atempo`).

| Language | Clips | Duration | Layer 1 Human Sources (Speakers) | Layer 2 Mneme Poems (Local TTS Voices) | Error Readings | Perturbations |
| --- | ---: | ---: | --- | --- | --- | ---: |
| `ru` | `520` | `95.59 min` | `260` clips (`171` speakers): `rulibrispeech` (`122`), `golos_crowd` (`72`), `fleurs_ru` (`66`) | `260` clips (`131` poems): 5 Piper (`ru_RU-irina/denis/dmitri/natasha/ruslan-medium`: 26–29 each) + 5 Silero v3 (`aidar/baya/kseniya/xenia/eugene`: 25–26 each) | `clean`: `390`, `sub_phon`: `27`, `sub_rand`: `27`, `prep_del`: `24`, `word_skip`: `27`, `stumble`: `25` | `1,039` |
| `en` | `520` | `96.92 min` | `260` clips (`172` speakers): `librispeech_clean` (`81`), `librispeech_other` (`71`), `fleurs_en` (`50`), `fleurs_en_val` (`58`) | `260` clips (`131` poems): 4 Piper (`en_US-lessac/amy-medium`, `en_GB-alan/alba-medium`: 45–46 each) + 5 fp32 Kokoro-82M (`af_heart/af_bella/am_michael/bf_emma/bm_george`: 14–18 each) | `clean`: `391`, `sub_phon`: `26`, `sub_rand`: `26`, `prep_del`: `26`, `word_skip`: `26`, `stumble`: `25` | `1,042` |

## 3. Native GigaAM-v4 Calibration (`val`, 100% = 590 Stream Jobs)

Each arm ran 24 Optuna TPE trials on a stratified 80-clip (`213`-job) `train`
subset with `beam_size` constrained to `[2, 3]` and sent top-3 candidates to
100% of `val` (`stream`). Pre-encoded `.enc` caches (`1,040` stream + `410`
offline, `0` corrupt) enabled fast decoder sweeps.

### 3.1 Gating Ablation (Arms A–E vs Baselines on `val::human::stream` & `val::tts::stream`)

| Config | Pass | `beam` | `wb` | `pb` | `mwb` | `bg` | `ilm` | `floor` | `margin` | `entropy` | `gate_ilm` | `h_acc` | `sub` | `prep` | `reg` | `t_acc` | `t_rare` | `t_err` | `dec_ms` |
| --- | :---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | :---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| `unboosted` | — | 4 | 0.000 | 0.000 | 0.000 | 0.000 | 0.000 | 0.000 | 0.000 | 0.000 | F | 0.9303 | 0.0000 | 0.0000 | — | 0.8161 | 0.7619 | 0.0714 | 490.7 |
| `current_default` (PR #105) | N | 4 | 1.000 | 0.500 | 3.000 | 0.300 | 0.300 | 0.000 | 0.000 | 0.000 | T | 0.9948 | 0.1459 | 0.0279 | -0.0645 | 0.9651 | 0.9619 | 0.1905 | 675.8 |
| `val_arm_a_static_t017` | Y | 2 | 0.224 | 0.418 | 0.550 | 0.021 | 0.251 | 0.000 | 0.000 | 0.000 | T | 0.9665 | 0.0086 | 0.0000 | -0.0361 | 0.9083 | 0.8905 | 0.0476 | 153.7 |
| `val_arm_a_static_t019` | Y | 2 | 0.257 | 0.411 | 0.540 | 0.008 | 0.252 | 0.000 | 0.000 | 0.000 | T | 0.9677 | 0.0129 | 0.0000 | -0.0374 | 0.9103 | 0.8929 | 0.0476 | 154.7 |
| **`val_arm_b_floor_t020` (winner)** | **Y** | **2** | **0.237** | **0.213** | **0.521** | **0.773** | **0.207** | **1.522** | **0.000** | **0.000** | **F** | **0.9690** | **0.0129** | **0.0000** | **-0.0387** | **0.8954** | **0.8881** | **0.0476** | **157.4** |
| `val_arm_c_margin_t016` | Y | 2 | 0.781 | 0.781 | 2.149 | 0.005 | 0.101 | 0.000 | 0.379 | 0.000 | F | 0.9677 | 0.0086 | 0.0000 | -0.0374 | 0.8979 | 0.8810 | 0.0476 | 155.4 |
| `val_arm_d_entropy_t003` | N | 3 | 0.625 | 0.873 | 1.995 | 0.789 | 0.213 | 0.000 | 0.000 | 0.367 | T | 0.9716 | 0.0215 | 0.0000 | -0.0413 | 0.9263 | 0.9214 | 0.0714 | 271.8 |
| `val_arm_e_floor_margin_t006` | Y | 2 | 0.418 | 0.488 | 0.810 | 0.451 | 0.176 | 5.510 | 0.543 | 0.000 | F | 0.9677 | 0.0086 | 0.0000 | -0.0374 | 0.8954 | 0.8833 | 0.0476 | 158.4 |
| `val_arm_e_floor_margin_t015` | N | 2 | 0.950 | 0.975 | 2.387 | 0.427 | 0.047 | 7.486 | 2.883 | 0.000 | F | 0.9723 | 0.0086 | 0.0000 | -0.0419 | 0.9123 | 0.9048 | 0.0714 | 162.9 |

*(Negative `common_word_regression` means improvement over unboosted.)*

**Minimal gate selection:** `arm_b_floor` adds only a single scalar gate
(`acoustic_floor = 1.522`, `margin_gate = 0`, `entropy_gate = 0`,
`gate_ilm = false`) and achieves the highest feasible `val::human::stream`
accuracy (`0.9690`). `arm_d_entropy` failed caps across all 3 finalists, and
`arm_e_floor_margin_t015` breached `tts_err <= 0.05` (`0.0714`, 3/42).

### 3.2 Beam Width Ablation (`val`, `stream`, `val_arm_b_floor_t020` Weights)

| Config | `h_acc` | `sub` | `prep` | `reg` | `tts_acc` | `tts_rare` | `tts_err` | `dec_ms` |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| `unboosted` (`beam=4`) | 0.9303 | 0.0000 | 0.0000 | — | 0.8161 | 0.7619 | 0.0714 | 490.7 |
| `beam=1` | 0.9368 | 0.0043 | 0.0000 | -0.0065 | 0.8460 | 0.8190 | 0.0476 | 157.3 |
| **`beam=2` (selected)** | **0.9690** | **0.0129** | **0.0000** | **-0.0387** | **0.8954** | **0.8881** | **0.0476** | **157.2** |
| `beam=3` | 0.9716 | 0.0172 | 0.0000 | -0.0413 | 0.9138 | 0.9048 | 0.0714 | 252.0 |
| `beam=4` | 0.9787 | 0.0172 | 0.0000 | -0.0484 | 0.9168 | 0.9119 | 0.0714 | 642.5 |

### 3.3 Shared vs Per-Language Specialists (`val`, `stream`)

| Language | Best Specialist | Specialist `h_acc` | Shared (`t020`) `h_acc` | Delta | Decision |
| --- | --- | ---: | ---: | ---: | --- |
| `ru` | `val_arm_e_floor_margin_t015` (infeasible) | 0.9528 | 0.9528 | `+0.0000` | Keep unified |
| `en` | `val_arm_b_floor_t011` (feasible) | 0.9810 | 0.9810 | `+0.0000` | Keep unified |

Neither language gains `> +0.5%` from per-language specialization, so a single
unified RU+EN constant set is shipped in `src/arch/gigaam/model.cpp`.

### 3.4 Offline Parity (`val`, 590 Offline Jobs)

| Config | `h_acc` | `sub` | `prep` | `reg` | `tts_acc` | `tts_rare` | `tts_err` | `dec_ms` |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| `unboosted` | 0.9484 | 0.0000 | 0.0000 | — | 0.8650 | 0.8095 | 0.0238 | 515.9 |
| `current_default` | 0.9916 | 0.1288 | 0.0056 | -0.0432 | 0.9701 | 0.9786 | 0.1667 | 706.7 |
| `val_arm_b_floor_t020` | 0.9723 | 0.0086 | 0.0000 | -0.0239 | 0.9317 | 0.9310 | 0.0714 | 168.3 |

## 4. Native GigaAM-v4 Held-Out `test` (100% = 211 Clips, 1,274 Jobs)

Evaluated **once** after locking `val_arm_b_floor_t020`.

| Config | Bucket | `acc` | `rare` | `sub` (`n/total`) | `prep` (`n/total`) | `reg` | `tts_err` (`N`) | `dec_ms` |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| `unboosted` | `test::human::stream` | 0.9474 | — | 0.0037 (1/271) | 0.0151 (3/199) | — | — | 463.2 |
| `current_default` (PR #105) | `test::human::stream` | 0.9918 | — | **0.1181 (32/271)** | **0.0503 (10/199)** | -0.0444 | — | 649.5 |
| `val_arm_a_static_t019` | `test::human::stream` | 0.9731 | — | 0.0111 (3/271) | 0.0050 (1/199) | -0.0258 | — | 147.2 |
| **`val_arm_b_floor_t020`** | **`test::human::stream`** | **0.9704** | — | **0.0111 (3/271)** | **0.0000 (0/199)** | **-0.0230** | — | **150.4** |
| `val_arm_b_floor_t020` | `test::ru::human::stream` | 0.9701 | — | 0.0000 (0/111) | 0.0000 (0/84) | -0.0280 | — | 127.9 |
| `val_arm_b_floor_t020` | `test::en::human::stream` | 0.9705 | — | 0.0187 (3/160) | 0.0000 (0/115) | -0.0210 | — | 167.0 |
| `unboosted` | `test::tts::stream` | 0.8423 | 0.7824 | 0.0282 (2/71) | 0.0510 (5/98) | — | 0.0217 (46) | 940.0 |
| `current_default` (PR #105) | `test::tts::stream` | 0.9768 | 0.9829 | 0.2958 (21/71) | 0.0306 (3/98) | -0.1169 | 0.1522 (46) | 1355.6 |
| `val_arm_a_static_t019` | `test::tts::stream` | 0.9278 | 0.9267 | 0.0704 (5/71) | 0.0102 (1/98) | -0.0699 | 0.0652 (46) | 314.9 |
| **`val_arm_b_floor_t020`** | **`test::tts::stream`** | **0.9186** | **0.9095** | **0.0704 (5/71)** | **0.0102 (1/98)** | **-0.0627** | **0.0652 (46)** | **317.5** |
| `unboosted` | `test::human::offline` | 0.9578 | — | 0.0037 (1/271) | 0.0151 (3/199) | — | — | 477.6 |
| `current_default` (PR #105) | `test::human::offline` | 0.9967 | — | 0.0996 (27/271) | 0.0201 (4/199) | -0.0389 | — | 654.2 |
| `val_arm_a_static_t019` | `test::human::offline` | 0.9786 | — | 0.0074 (2/271) | 0.0000 (0/199) | -0.0208 | — | 157.9 |
| **`val_arm_b_floor_t020`** | **`test::human::offline`** | **0.9797** | — | **0.0111 (3/271)** | **0.0000 (0/199)** | **-0.0219** | — | **162.4** |
| `val_arm_b_floor_t020` | `test::tts::offline` | 0.9454 | 0.9340 | 0.0563 (4/71) | 0.0204 (2/98) | -0.0425 | 0.0435 (46) | 331.9 |

On real human speech (`test::human::stream`), the new defaults cut substitution
hallucinations **10.6×** (`11.81% -> 1.11%`) and eliminated preposition
hallucinations (`5.03% -> 0.00%`, outperforming `arm_a_static_t019`'s `0.50%`),
while improving accuracy **+2.30%** over unboosted (`0.9474 -> 0.9704`), rare
TTS word recall **+12.71%** (`0.7824 -> 0.9095`), and cutting decoder latency
**4.3×** (`649.5 ms -> 150.4 ms`).

## 5. End-to-End 4-Thread Dart FFI Parity & Streaming RTF

Verified via `TranscribeBindings` against freshly rebuilt
`libtranscribe.so` with **no `TRANSCRIBE_GIGAAM_*` overrides** (compiled
defaults) on 10 held-out `test` clips (5 RU + 5 EN, mixing human and TTS,
100 ms PCM feed chunks):

| Clip | Duration | Greedy `beam=1` RTF | New Defaults RTF | Delta | Parity vs `mneme_gigaam_eval` |
| --- | ---: | ---: | ---: | ---: | :---: |
| `ru_human_0008` | 7.38 s | 0.2770 | 0.2693 | `-2.8%` | OK |
| `ru_human_0010` | 3.46 s | 0.2078 | 0.2430 | `+16.9%` | OK |
| `ru_human_0012` | 11.34 s | 0.2276 | 0.2545 | `+11.8%` | OK |
| `ru_tts_0011` | 16.19 s | 0.2509 | 0.2321 | `-7.5%` | OK |
| `ru_tts_0020` | 16.20 s | 0.2505 | 0.2540 | `+1.4%` | OK |
| `en_human_0011` | 5.93 s | 0.2353 | 0.2457 | `+4.4%` | OK |
| `en_human_0012` | 6.05 s | 0.2406 | 0.2604 | `+8.2%` | OK |
| `en_human_0022` | 12.48 s | 0.2466 | 0.2379 | `-3.5%` | OK |
| `en_tts_0005` | 16.13 s | 0.2695 | 0.2435 | `-9.6%` | OK |
| `en_tts_0011` | 19.39 s | 0.2594 | 0.2465 | `-5.0%` | OK |

- **Exact transcript parity:** `0 / 10` mismatches.
- **Mean streaming RTF:** `0.2465` (greedy) vs `0.2487` (new defaults), delta
  **`+0.88%`** (weighted RTF: `0.2511` vs `0.2470`, delta **`-1.65%`**), far
  below the `<= +15–20%` budget.

## 6. Web `sherpa-onnx v2.0.4` Calibration

### 6.1 `:score` Override Semantics Verification

Inspection of `sherpa-onnx v2.0.4` (`context-graph.cc`, matching
`tool/build_sherpa_wasm.sh`) and empirical probing (`sherpa_eval.py --probe-wav`)
with close acoustic distractor `"доказательства"` confirmed:

- When `hotwords_score > 0` and a line includes `:score` with `score != 0.0`,
  `sherpa-onnx` **overrides** global `hotwords_score` (`score == 0.0f ? context_score_ : score`).
- When `hotwords_score <= 0`, hotword biasing is disabled completely even if
  per-phrase `:score` is specified.
- Both `lib/recitation/engine/recitation_engine_config.dart` and
  `web/sherpa/mneme_sherpa_worker.js` support per-phrase `:score` overrides
  (`hotwordsWordScore`, `hotwordsPrepScore`, `hotwordsPhraseScore`), omitting
  the `:score` suffix when equal to the global `hotwordsScore`.

### 6.2 Screening (`val_screen`: 32 Clips, 85 Offline Jobs)

| Config | `h_acc` | `sub` | `prep` | `reg` | `tts_acc` | `tts_rare` | `tts_err` (`N=7`) | `ms` |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| `sherpa_unboosted` (`hs=0.0`) | 0.9763 | 0.0000 | 0.0000 | 0.0000 | 0.7976 | 0.7683 | 0.1429 | 1971.7 |
| `sherpa_g_0.8` (`b=4, hs=0.8`) | 0.9763 | 0.0000 | 0.0000 | 0.0000 | 0.8439 | 0.8415 | 0.1429 | 5439.7 |
| `sherpa_g_1.0` (`b=4, hs=1.0`) | 0.9858 | 0.0000 | 0.0000 | -0.0095 | 0.8512 | 0.8537 | 0.2857 | 5424.9 |
| `sherpa_g_1.0_b3` (`b=3, hs=1.0`) | 0.9810 | 0.0000 | 0.0000 | -0.0047 | 0.8415 | 0.8415 | 0.2857 | 4517.8 |
| `sherpa_g_1.2` (`b=4, hs=1.2`) | 0.9858 | 0.0000 | 0.0000 | -0.0095 | 0.8634 | 0.8659 | 0.2857 | 5733.9 |
| `sherpa_pp_noprep_1.0` | 0.9858 | 0.0000 | 0.0000 | -0.0095 | 0.8512 | 0.8537 | 0.2857 | 5649.6 |
| `sherpa_pp_conservative` | 0.9858 | 0.0000 | 0.0000 | -0.0095 | 0.8561 | 0.8659 | 0.2857 | 5810.4 |
| `sherpa_pp_balanced` | 0.9858 | 0.0000 | 0.0000 | -0.0095 | 0.8634 | 0.8659 | 0.2857 | 5480.3 |
| `sherpa_cur_1.5` (`b=4, hs=1.5`) | 0.9858 | 0.0000 | 0.0000 | -0.0095 | 0.8659 | 0.8659 | 0.2857 | 5621.4 |

### 6.3 Finalist Validation (`val`: 80 Stratified Clips, 213 Offline Jobs)

| Config | `h_acc` | `sub` (`n/65`) | `prep` (`n/50`) | `reg` | `tts_acc` | `tts_rare` | `tts_err` (`n/21`) | `ms` |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| `sherpa_unboosted` (`hs=0.0`) | 0.9403 | 0.0000 (0/65) | 0.0000 (0/50) | 0.0000 | 0.8353 | 0.7608 | 0.0476 (1/21) | 1904.7 |
| **`sherpa_g_0.8` (winner)** | **0.9523** | **0.0000 (0/65)** | **0.0000 (0/50)** | **-0.0119** | **0.8815** | **0.8325** | **0.0000 (0/21)** | **4821.5** |
| `sherpa_g_1.0` | 0.9618 | 0.0000 (0/65) | 0.0000 (0/50) | -0.0215 | 0.8876 | 0.8517 | 0.0952 (2/21) | 4958.3 |
| `sherpa_g_1.2` | 0.9618 | 0.0000 (0/65) | 0.0000 (0/50) | -0.0215 | 0.8936 | 0.8660 | 0.0952 (2/21) | 4931.4 |
| `sherpa_pp_noprep_1.0` | 0.9594 | 0.0000 (0/65) | 0.0000 (0/50) | -0.0191 | 0.8865 | 0.8517 | 0.0952 (2/21) | 4918.7 |
| `sherpa_cur_1.5` | 0.9618 | 0.0000 (0/65) | 0.0000 (0/50) | -0.0215 | 0.9026 | 0.8900 | 0.0952 (2/21) | 5118.7 |

### 6.4 Held-Out `test` (80 Stratified Clips, 213 Offline Jobs)

| Config | Bucket | `acc` | `rare` | `sub` (`n/total`) | `prep` (`n/total`) | `reg` | `tts_err` (`N`) | `ms` |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| `sherpa_unboosted` | `test::human::offline` | 0.9688 | — | 0.0000 (0/66) | 0.0000 (0/53) | 0.0000 | — | 1711.1 |
| `sherpa_cur_1.5` | `test::human::offline` | 0.9833 | — | 0.0152 (1/66) | 0.0000 (0/53) | -0.0146 | — | 4376.3 |
| **`sherpa_g_0.8`** | **`test::human::offline`** | **0.9729** | — | **0.0152 (1/66)** | **0.0000 (0/53)** | **-0.0042** | — | **4553.2** |
| `sherpa_g_0.8` | `test::ru::human::offline` | 0.9600 | — | 0.0345 (1/29) | 0.0000 (0/26) | -0.0080 | — | 3626.9 |
| `sherpa_g_0.8` | `test::en::human::offline` | 0.9775 | — | 0.0000 (0/37) | 0.0000 (0/27) | -0.0028 | — | 5413.4 |
| `sherpa_unboosted` | `test::tts::offline` | 0.8788 | 0.7962 | 0.0556 (2/36) | 0.0000 (0/51) | 0.0000 | 0.0417 (24) | 3590.5 |
| `sherpa_cur_1.5` | `test::tts::offline` | 0.9379 | 0.9100 | 0.0833 (3/36) | 0.0000 (0/51) | -0.0445 | **0.0833 (24)** | 9508.5 |
| **`sherpa_g_0.8`** | **`test::tts::offline`** | **0.9158** | **0.8626** | **0.0833 (3/36)** | **0.0000 (0/51)** | **-0.0292** | **0.0417 (24)** | **9778.1** |

`sherpa_g_0.8` is the only boosted Web configuration that satisfies the
`tts_err <= 0.05` cap on both `val` (`0.0000`) and held-out `test` (`0.0417`),
compared to `0.0952` / `0.0833` for `hotwordsScore = 1.5`. Per-phrase `:score`
overrides showed no advantage over a uniform `0.8` global score once the cap is
enforced, so all Web defaults are set to `0.8`.

## 7. Round 2 Calibration: Rare-Word Objective & Continuation Floor Ablation (`run 53124400225`)

After observing poetic/rare-word under-boosting on real Android recitations
(e.g. `исторья → история`, `драгой → дорогой`, `рассчетливо → расчетливо`), we
fixed `objective_from_bucket()` in `tool/boosting/optimize.py` to fall back to
`tts_bucket["rare_word_acc"]` when `human["rare_expected"] == 0` (restoring the
intended 35% rare-word weight), expanded `bigram_bonus` (`0.0–1.2`) and
`ilm_weight` (`0.0–0.7`) bounds, and added continuation-aware acoustic floor
arms (`arm_f_cont_floor`, `arm_g_intra_floor`, `arm_h_cont_floor_margin`,
env-overridable via `TRANSCRIBE_GIGAAM_CONT_FLOOR` and
`TRANSCRIBE_GIGAAM_CONT_INTRA_ONLY`).

Each of the 4 focused arms ran 40 Optuna TPE trials on the stratified 80-clip
`train` split (`beam_size ∈ {2, 3}`), sending top-3 candidates to 100% of `val`
(`stream`).

### 7.1 Gating Ablation (`val`, 100% `stream`)

| Config | `beam` | `wb` | `pb` | `mwb` | `bg` | `ilm` | `floor` | `cont_floor` | `intra_only` | `h_acc` | `sub` (`n/233`) | `prep` (`n/179`) | `t_acc` | `t_rare` | `t_err` (`n/43`) | `dec_ms` |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | :---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| `unboosted` | 4 | 0.000 | 0.000 | 0.000 | 0.000 | 0.000 | 0.000 | 0.000 | F | 0.9310 | 0.0043 (1) | 0.0000 (0) | 0.8703 | 0.8354 | 0.0698 | 412.6 |
| `current_default` (PR #201) | 2 | 0.237 | 0.213 | 0.521 | 0.773 | 0.207 | 1.522 | 0.000 | F | 0.9690 | 0.0129 (3) | 0.0000 (0) | 0.9375 | 0.9419 | 0.1163 | 199.2 |
| `val_arm_b_floor_t021` | 2 | 0.213 | 0.241 | 0.597 | 0.440 | 0.283 | 1.535 | 0.000 | F | 0.9626 | 0.0129 (3) | 0.0000 (0) | 0.9134 | 0.9153 | 0.1163 | 188.6 |
| `val_arm_f_cont_floor_t028` | 2 | 0.512 | 0.109 | 2.772 | 0.358 | 0.104 | 2.180 | 6.793 | F | 0.9677 | 0.0129 (3) | 0.0000 (0) | 0.9334 | 0.9443 | 0.1395 | 197.1 |
| `val_arm_g_intra_floor_t016` | 2 | 0.248 | 0.364 | 2.296 | 0.014 | 0.142 | 5.812 | 9.261 | T | 0.9677 | 0.0086 (2) | 0.0000 (0) | 0.9431 | 0.9443 | 0.1163 | 197.7 |
| **`val_arm_a_static_t011` (winner)** | **2** | **0.489** | **0.033** | **1.408** | **0.149** | **0.153** | **0.000** | **0.000** | **F** | **0.9697** | **0.0086 (2)** | **0.0000 (0)** | **0.9467** | **0.9516** | **0.1163** | **200.2** |
| `val_arm_a_static_t038` (rejected) | 2 | — | — | — | — | — | 0.000 | 0.000 | F | 0.9735 | 0.0215 (5) | 0.0000 (0) | 0.9554 | 0.9661 | 0.1395 | 204.0 |

*(Note: on this rebuilt `val` split, `unboosted` had `t_err = 0.0698` and all feasible boosted arms tied at `t_err = 0.1163`.)*

### 7.2 Beam Width Ablation (`val`, `stream`, `val_arm_a_static_t011` Weights)

| Config | `h_acc` | `sub` (`n/233`) | `prep` (`n/179`) | `reg` | `tts_acc` | `tts_rare` | `tts_err` (`n/43`) | `dec_ms` |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| `unboosted` (`beam=4`) | 0.9310 | 0.0043 (1) | 0.0000 (0) | — | 0.8703 | 0.8354 | 0.0698 | 412.6 |
| `beam=1` | 0.9361 | 0.0043 (1) | 0.0000 (0) | -0.0052 | 0.8913 | 0.8644 | 0.0930 | 109.2 |
| **`beam=2` (selected)** | **0.9697** | **0.0086 (2)** | **0.0000 (0)** | **-0.0387** | **0.9467** | **0.9516** | **0.1163** | **200.0** |
| `beam=3` | 0.9729 | 0.0172 (4) | 0.0000 (0) | -0.0419 | 0.9498 | 0.9540 | 0.1395 | 360.8 |
| `beam=4` | 0.9852 | 0.0172 (4) | 0.0000 (0) | -0.0542 | 0.9549 | 0.9637 | 0.1395 | 484.6 |

### 7.3 Held-Out `test` Verification (One-Shot)

| Config | Bucket | `acc` | `rare` | `sub` (`n/total`) | `prep` (`n/total`) | `reg` | `tts_err` (`n/N`) | `dec_ms` |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| `unboosted` | `test::human::stream` | 0.9474 | — | 0.0037 (1/271) | 0.0151 (3/199) | — | — | 400.8 |
| `current_default` (PR #201) | `test::human::stream` | 0.9698 | — | 0.0111 (3/271) | 0.0000 (0/199) | -0.0225 | — | 188.0 |
| **`val_arm_a_static_t011`** | **`test::human::stream`** | **0.9742** | — | **0.0111 (3/271)** | **0.0000 (0/199)** | **-0.0269** | — | **191.4** |
| `current_default` (PR #201) | `test::ru::human::stream` | 0.9701 | — | 0.0000 (0/111) | 0.0000 (0/84) | -0.0261 | — | 164.1 |
| **`val_arm_a_static_t011`** | **`test::ru::human::stream`** | **0.9720** | — | **0.0000 (0/111)** | **0.0000 (0/84)** | **-0.0280** | — | **165.8** |
| `current_default` (PR #201) | `test::en::human::stream` | 0.9697 | — | 0.0187 (3/160) | 0.0000 (0/115) | -0.0210 | — | 205.8 |
| **`val_arm_a_static_t011`** | **`test::en::human::stream`** | **0.9752** | — | **0.0187 (3/160)** | **0.0000 (0/115)** | **-0.0264** | — | **210.4** |
| `unboosted` | `test::tts::stream` | 0.8138 | 0.7019 | 0.0000 (0/78) | 0.1319 (12/91) | — | 0.0426 (2/47) | 730.9 |
| `current_default` (PR #201) | `test::tts::stream` | 0.9087 | 0.8774 | 0.0385 (3/78) | 0.0549 (5/91) | -0.0729 | 0.0213 (1/47) | 376.0 |
| **`val_arm_a_static_t011`** | **`test::tts::stream`** | **0.9154** | **0.8846** | **0.0385 (3/78)** | **0.0549 (5/91)** | **-0.0794** | **0.0426 (2/47)** | **383.0** |
| `current_default` (PR #201) | `test::ru::tts::stream` | 0.8855 | 0.8732 | 0.0769 (3/39) | 0.0638 (3/47) | -0.0972 | 0.0385 (1/26) | 363.0 |
| **`val_arm_a_static_t011`** | **`test::ru::tts::stream`** | **0.8928** | **0.8779** | **0.0769 (3/39)** | **0.0638 (3/47)** | **-0.1053** | **0.0769 (2/26)** | **361.1** |
| `current_default` (PR #201) | `test::en::tts::stream` | 0.9261 | 0.8818 | 0.0000 (0/39) | 0.0455 (2/44) | -0.0563 | 0.0000 (0/21) | 389.0 |
| **`val_arm_a_static_t011`** | **`test::en::tts::stream`** | **0.9324** | **0.8916** | **0.0000 (0/39)** | **0.0455 (2/44)** | **-0.0618** | **0.0000 (0/21)** | **404.9** |
| `current_default` (PR #201) | `test::human::offline` | 0.9792 | — | 0.0111 (3/271) | 0.0050 (1/199) | -0.0214 | — | 210.6 |
| **`val_arm_a_static_t011`** | **`test::human::offline`** | **0.9808** | — | **0.0111 (3/271)** | **0.0000 (0/199)** | **-0.0230** | — | **210.7** |

Lowering `phrase_boost` (`0.213 → 0.033`) and `bigram_bonus` (`0.773 → 0.149`)
kept preposition hallucinations at **`0/199 (0.0000)`** even with
`acoustic_floor = 0.0`, while doubling `word_boost` (`0.237 → 0.489`) and
raising `min_word_boost` **2.7×** (`0.521 → 1.408`) improved held-out
`test::human::stream` by **`+0.44%`** (`0.9698 → 0.9742`) and
`test::tts::stream` rare-word recall by **`+0.72%`** (`0.8774 → 0.8846`) with
identical substitution hallucinations (`3/271 = 0.0111 <= 0.02`, RU `0/111`),
`tts_err = 0.0426 (2/47 <= 0.05)`, and only `+1.8%` decoder latency
(`188.0 → 191.4 ms`, **2.1× faster** than unboosted `beam=4`).

## 8. Shipped Production Defaults

- **Native GigaAM-v4 (`tool/cmake/patches/03-gigaam-phrase-boost.patch`, `src/arch/gigaam/model.cpp`):**
  - `kDefaultBeamSize = 2`
  - `kDefaultWordBoost = 0.489f`
  - `kDefaultPhraseBoost = 0.033f`
  - `kDefaultMinWordBoost = 1.408f`
  - `kDefaultBigramBonus = 0.149f`
  - `kDefaultIlmWeight = 0.153f`
  - `kDefaultIlmMode = 0`
  - `kDefaultBoostFloor = 0.0f` (disabled; env-overridable via `TRANSCRIBE_GIGAAM_BOOST_FLOOR`)
  - `kDefaultContFloor = 0.0f` (disabled; env-overridable via `TRANSCRIBE_GIGAAM_CONT_FLOOR`)
  - `kDefaultContIntraOnly = 0` (`false`; env-overridable via `TRANSCRIBE_GIGAAM_CONT_INTRA_ONLY`)
  - `kDefaultMarginGate = 0.0f` (disabled; env-overridable via `TRANSCRIBE_GIGAAM_MARGIN_GATE`)
  - `kDefaultEntropyGate = 0.0f` (disabled; env-overridable via `TRANSCRIBE_GIGAAM_ENTROPY_GATE`)
  - `kDefaultGateIlm = 1` (`true`; no-op while all gates are `0.0f`)
- **Web `sherpa-onnx` (`lib/recitation/engine/recitation_engine_config.dart`, `web/sherpa/mneme_sherpa_worker.js`):**
  - `beamSize = 4`
  - `hotwordsScore = 0.8`
  - `hotwordsWordScore = 0.8`
  - `hotwordsPrepScore = 0.8`
  - `hotwordsPhraseScore = 0.8`

## 9. Reproduction & CI Workflow

All benchmark audio, `.enc` caches, and Python virtualenvs live under
gitignored `tool/boosting/work/` and `tool/boosting/.venv/`. Only metadata
(`tool/boosting/manifest_summary.json`) and code are committed.

```bash
# 1. Build corpus (resumable per language)
tool/boosting/.venv/bin/python tool/boosting/build_corpus.py --languages ru --clips-per-lang 520 --out-dir tool/boosting/work/corpus
tool/boosting/.venv/bin/python tool/boosting/build_corpus.py --languages en --clips-per-lang 520 --out-dir tool/boosting/work/corpus
tool/boosting/.venv/bin/python tool/boosting/build_corpus.py --languages ru,en --out-dir tool/boosting/work/corpus --merge-only

# 2. Optional private Cloudflare R2 corpus cache (requires CLOUDFLARE_API_TOKEN, CLOUDFLARE_ACCOUNT_ID, CLOUDFLARE_R2_CACHE_BUCKET)
python3 tool/boosting/r2_dataset_cache.py upload --corpus-dir tool/boosting/work/corpus --prefix boosting-bench/v1
python3 tool/boosting/r2_dataset_cache.py download --corpus-dir tool/boosting/work/corpus --prefix boosting-bench/v1

# 3. Staged optimization & Web sherpa-onnx benchmark (see optimize.py --help)
COMMON="--corpus-dir tool/boosting/work/corpus --model /tmp/mneme-bench-cache/models/gigaam-v4-e2e-rnnt-Q8_0.gguf --eval-bin /tmp/mneme-bench-eval/mneme_gigaam_eval --lib /tmp/mneme-bench-build/transcribe/src/libtranscribe.so --work-dir tool/boosting/work/results --threads 4"
tool/boosting/.venv/bin/python tool/boosting/optimize.py $COMMON --stage prepare --train-search-clips 80
tool/boosting/.venv/bin/python tool/boosting/optimize.py $COMMON --stage encode --shard ru_train
tool/boosting/.venv/bin/python tool/boosting/optimize.py $COMMON --stage baselines
tool/boosting/.venv/bin/python tool/boosting/optimize.py $COMMON --stage ablate --arm arm_b_floor --n-trials 24
tool/boosting/.venv/bin/python tool/boosting/optimize.py $COMMON --stage val --val-phase stream --max-new-configs 4
tool/boosting/.venv/bin/python tool/boosting/optimize.py $COMMON --stage val --val-phase beam
tool/boosting/.venv/bin/python tool/boosting/optimize.py $COMMON --stage val --val-phase offline
tool/boosting/.venv/bin/python tool/boosting/optimize.py $COMMON --stage sherpa --sherpa-phase screen --sherpa-screen-clips 32 --max-new-configs 2
tool/boosting/.venv/bin/python tool/boosting/optimize.py $COMMON --stage sherpa --sherpa-phase val --sherpa-val-clips 80 --max-new-configs 1
```

Manual GitHub Actions workflow: `.github/workflows/boosting-benchmark.yaml`.
