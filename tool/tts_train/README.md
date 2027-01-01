# Обучение русского NeuTTS Mini 1 для Mneme (RTX 4090)

Этот каталог (`tool/tts_train/`) содержит готовый воспроизводимый пайплайн для дообучения [`neuphonic/neutts-mini-1`](https://huggingface.co/neuphonic/neutts-mini-1) (~37M backbone + ~10M frozen SEANet decoder, ~78 MB Q8_0 GGUF без voice encoder) под русский язык на **RTX 4090 (24 GB VRAM)** с поддержкой:

- **универсальных опциональных ударений (`\u0301`)** через режим 40/20/40 (`MNEME_STRESS_KEEP_PROB=0.40`, `MNEME_STRESS_PARTIAL_PROB=0.20`, 40% plain; буква `ё` сохраняется всегда);
- **поэтической декламации по строфам** (2–4 строки с мягкими паузами на переносе строки);
- **коротких подсказок** (1–3 слова без затухания и скачков F0);
- **2–3 встроенных студийных голосов `.mtv`** из `langswap/dialogs-ru-emotional-conversations` (`OpenRAIL`, фильтр `DIALOGS_EMOTIONS=neutral,poem` с предпочтением повествовательных референсов);
- **чистого датасет-стека без NC-ND и SA** (`Dialogs` + `RuLS` + `Common Voice 28.0 ru` `CC0-1.0` через Mozilla Data Collective или fallback `fsicoli/common_voice_17_0` + опционально `M-AILABS` `BSD-3-Clause`, `fleurs_val` `CC-BY-4.0`, синтетика от Apache-2.0 `Qwen3-TTS-12Hz-1.7B-Base`).

---

## Аудит лицензий датасетов

| Источник | Лицензия | Статус | Примечания |
|---|---|---|---|
| `istupakov/russian_librispeech` (`ruls`) | Public Domain (LibriVox) / `CC-BY-4.0` | ✅ Используется (по умолчанию) | ~98 ч, `speaker_id` из пути, пол проверяется по F0 (`pyin` + автокорреляция). |
| `Common Voice Scripted Speech 28.0 — Russian` (`common_voice`, `MDC_API_KEY` / `CV_DIR`) | `CC0-1.0` (Public Domain) + условия MDC | ✅ Рекомендуется | `cmxnw26pm00dh06mnrvfgbm1t` на [Mozilla Data Collective](https://mozilladatacollective.com/datasets/cmxnw26pm00dh06mnrvfgbm1t) (257.49 ч validated, 3 800 дикторов, 6.64 GB). По умолчанию берётся `validated` (за вычетом `test.tsv`), лимит `MAX_CV_HOURS=60`. **Важно:** MDC запрещает идентификацию дикторов, рехостинг и клонирование голосов CV — встроенные `.mtv` делаются только из `Dialogs`. |
| `fsicoli/common_voice_17_0` (`common_voice`, fallback без `MDC_API_KEY`) | `CC0-1.0` (Public Domain) | ✅ Fallback | Негейченное HF-зеркало (`CV_SPLITS=train,dev`), используется автоматически, если не заданы `MDC_API_KEY` и `CV_DIR`. |
| `LibriVox Russian Poetry` (`librivox_poetry`, Archive.org `collection:librivoxaudio`) | Public Domain / `CC0-1.0` | ✅ Используется (по умолчанию) | ~20–30 ч живой русской поэзии (Пушкин *Поэмы* / *Евгений Онегин*, Грибоедов *Горе от ума*, Анненский, Ершов, Мандельштам, Веневитинов и др.). Вежливый загрузчик (1 книга за раз, `LIBRIVOX_STREAMS=4` `Range`-потоков на zip с реконнектом при просадке скорости, `User-Agent`, пауза `LIBRIVOX_DELAY=3.0` с, опциональные S3-ключи `IA_ACCESS_KEY`/`IA_SECRET_KEY`, `.part`/`.part.json` докачка, circuit-breaker на 429/503) + параллельная нарезка по строфам через **GigaAM-v4 (`v4_rnnt`, MIT)** (встроенный `GigaAM VAD` + `word_timestamps`, запасной бэкенд `faster-whisper`) с чисткой интро/аутро LibriVox и лимитом `LIBRIVOX_MAX_SPEAKER_HOURS=8` на чтеца. |
| `langswap/dialogs-ru-emotional-conversations` (`dialogs`) | `OpenRAIL` | ✅ Используется (по умолчанию) | Royalty-free, коммерческое использование бесплатно, письменное согласие актёров, стандартные ограничения ответственного ИИ (тот же класс, что у базовой модели под NeuTTS Open License v1.1; не является SPDX permissive-лицензией). По умолчанию берём `neutral,poem`. |
| `M-AILABS ru_RU` (`mailabs`) | Modified `BSD-3-Clause` | ✅ Опционально (локально) | Архив `https://ics.tau-ceti.space/data/Training/stt_tts/ru_RU.tgz` (~46ч 47м, 3 диктора LibriVox, 16 kHz WAV с 0.5 с тишины). |
| `google/fleurs` (`fleurs_val`) | `CC-BY-4.0` | ✅ Только eval | Отложенная валидация. |
| `lab260/Balalaika-longform` | YouTube `CC BY` без версии | ❌ Исключён | Нет версии CC, независимого аудита прав на книги/озвучку и согласия дикторов на TTS; длинные 30–900 с сегменты с автотранскриптами. Удалён из кода и пайплайна. |
| `Vikhrmodels/ToneBooks` | Тег `apache-2.0` (недостоверный) | ❌ Отклонён | Внутри встречаются современные коммерческие аудиокниги с авторским правом без подтверждённого происхождения прав. |
| `RUSLAN` | `CC BY-NC-SA 4.0` | ❌ Запрещён | `NC` + `SA` запрещены правилами `AGENTS.md`. |
| `OpenSTT` / `Balalaika-SFT` | `CC BY-NC 4.0` | ❌ Запрещён | `NC` запрещена правилами `AGENTS.md`. |
| `SberDevices/Golos` | Custom SA-like | ❌ Запрещён | Copyleft/SA-условия несовместимы с `AGENTS.md`. |
| `SOVA RuDevices` | `CC-BY-4.0` | ⚠️ Не включён | Лицензия чистая, но нет `speaker_id` для multi-clip pairing (`--require-multi-clip`). |

---

## Состав файлов

| Файл | Назначение |
|---|---|
| `ru_text.py` | Тонкая обёртка вокруг **`RUNorm` (MIT)** и **`RUAccent` (MIT)**: типографика/паузы на `\n`, `+`→`\u0301`, восстановление `\u0301` для омографов при вызове `RUNorm`, 3-режимный stress-dropout (`full` / `partial` / `plain`, `40/20/40`), нарезка стихов на строфы с `word_map`. |
| `librivox_poetry.py` | Вежливый загрузчик русской поэзии Public Domain с LibriVox / Archive.org (1 кэшированный JSON-запрос каталога, 1 zip на книгу, `LIBRIVOX_STREAMS=4` `Range`-потоков с `tqdm` МБ/с, авто-реконнектом при просадке скорости, опциональными `IA_ACCESS_KEY`/`IA_SECRET_KEY`, `.part`/`.part.json` докачкой и защитой от 429/503) + параллельная GPU-сегментация по строфам через **GigaAM-v4 (`v4_rnnt`, MIT)** с встроенным `GigaAM VAD` и `word_timestamps` (запасной бэкенд `faster-whisper`), удалением интро/аутро LibriVox и галлюцинаций. |
| `prepare_ru_manifests.py` | Скачивание/кэширование датасетов (`dialogs`, `ruls`, `common_voice`, `librivox_poetry`, опционально `mailabs`, `fleurs_val`), декодирование через `soundfile` с fallback на `ffmpeg`, ресемплинг в mono 24 kHz FLAC/WAV, фильтр SNR/clipping, проверка пола по `pyin` F0 (с автокорреляционным NumPy fallback), нормализация **`RUNorm base`** → ударения и `ё` через **`RUAccent v2 cascade`**, создание `train.jsonl`, `val.jsonl`, `audit_20.jsonl`, `refs_dialogs.jsonl`. |
| `generate_poetry_synth.py` | Генерация синтетических строф и коротких подсказок голосами Masha/Dima/Sveta через Apache-2.0 `Qwen3-TTS-12Hz-1.7B-Base` (с `RUNorm` перед `RUAccent`) и фильтрацией по `faster-whisper` WER. |
| `patches/russian_normaliser.patch` | Патч для `neuphonic/neutts` (регистрация `language="ru"` в C++ `LightNormaliser` для офлайн-инференса на Android/Web, сохранение `\u0301`, числа/даты/аббревиатуры, безопасный AVX2 check). |
| `benchmarks/ru_poetry_prompts.jsonl` | 60 промптов для оценки: 20 классических строф, 15 коротких подсказок, 15 омографов с `\u0301` и 10 тех же омографов без ударений. |
| `eval_ru_poetry.py` | Автооценка: WER/CER через **GigaAM-v4 (`v4_rnnt`, MIT)** (голова `raw` для точного совпадения числительных; запасной бэкенд `faster-whisper`), тишина/обрывы, F0 gender-flips (с автокорреляционным fallback), speaker cosine similarity, CPU RTF и вердикт Go/No-Go. |
| `Containerfile` | Образ `docker.io/nvidia/cuda:12.6.3-devel-ubuntu24.04` с преднастроенными системными утилитами для запуска обучения в **Podman** с RTX 4090. |
| `run_pipeline.sh` | Пошаговый оркестратор (`fetch-poetry`, `prepare`, `pack`, `train-r1`, `train-r2`, `soup`, `voices`, `preview`, `eval`) с поддержкой `SOURCES=dialogs,ruls,common_voice,librivox_poetry`, `40/20/40` stress-dropout, `R1_STEPS=12000`, `R2_STEPS=1500`, авто-подбором весов источников и warm-start из EMA `backbone_fp32.safetensors`. |
| `requirements-ru.txt` | Python-зависимости (`torchcodec`, `runorm[ml,download]`, `ruaccent`, `uroman`, `hydra-core`, `omegaconf`, `sentencepiece` для `gigaam` и др.). |
| `test_ru_text.py` | Юнит-тесты для `ru_text.py`, 40/20/40 stress-dropout, JSONL-бенчмарка и целостности C++-патча. |
| `test_prepare_ru_manifests.py` | Юнит-тесты для парсинга TSV/CSV, MDC API/докачки, локального архива CV 28.0, фильтра эмоций, `ffmpeg`/F0 fallback и multi-source `split_train_val`. |
| `test_librivox_poetry.py` | Юнит-тесты для вежливого rate-limiter / backoff / circuit-breaker, zip-slip защиты, классификатора русской поэзии, фильтрации интро/аутро LibriVox и нарезки строф. |

---

## Что нужно заранее

1. **Linux + NVIDIA RTX 4090 (24 GB VRAM)** и CUDA (для `train_minitts.py` хватает < 6 GB VRAM в BF16; 24 GB нужны главным образом для быстрого `Qwen3-TTS` на этапе `synth` и больших батчей).
2. **~150–200 GB свободного места на NVMe SSD** (при использовании `AUDIO_FORMAT=flac` и локального кэша `dialogs`, `ruls`, `common_voice`).
   - Если рабочую папку лучше держать на другом диске, задай `export WORK_DIR=/mnt/nvme/neutts_ru`.
3. **Системные утилиты:** `podman` + `nvidia-container-toolkit` (CDI: `nvidia.com/gpu=all`). При запуске через `tool/tts_train/Containerfile` утилиты `git`, `python3`, `ffmpeg`, `cmake`, `ninja` уже предустановлены внутри образа (при нативном запуске на хосте поставь их отдельно).
4. **Доступ к Hugging Face и Mozilla Data Collective:**
   - Прими лицензионные условия **NeuTTS Open License v1.1** на странице [`neuphonic/neutts-mini-1`](https://huggingface.co/neuphonic/neutts-mini-1) и выполни `hf auth login` (или экспортируй `HF_TOKEN`).
   - Для **Common Voice 28.0 Russian**: прими условия датасета в браузере на [Mozilla Data Collective](https://mozilladatacollective.com/datasets/cmxnw26pm00dh06mnrvfgbm1t) и задай `MDC_API_KEY` (пайплайн скачает архив напрямую через REST API без сторонних MPL-зависимостей и закэширует в `/work/downloads/`).
5. **Лицензионный статус:** базовые веса `neutts-mini-1` и производный чекпоинт подчиняются **NeuTTS Open License v1.1** (бесплатно для исследований и коммерции до \$1M/год). Не добавляйте NC/ND-веса в `docs/model-lock.json` без явного обновления политики лицензий Mneme.

---

## Запуск в Podman (RTX 4090)

1. **Один раз настроить NVIDIA CDI и проверить GPU в Podman:**
   ```bash
   sudo nvidia-ctk cdi generate --output=/etc/cdi/nvidia.yaml
   podman run --rm --device nvidia.com/gpu=all --security-opt=label=disable \
     docker.io/nvidia/cuda:12.6.3-base-ubuntu24.04 nvidia-smi
   ```

2. **Собрать образ:**
   ```bash
   podman build -t mneme-tts-train -f tool/tts_train/Containerfile tool/tts_train
   ```

3. **Создать и запустить постоянный контейнер с RTX 4090:**
   ```bash
   export MNEME_REPO="$HOME/mneme"          # путь к локальному клону mneme
   export TTS_WORK="/mnt/nvme/tts_work"     # каталог на NVMe SSD (~150-200 GB свободно)
   mkdir -p "$TTS_WORK/home"

   podman run -d --name mneme-tts \
     --device nvidia.com/gpu=all \
     --security-opt=label=disable \
     --shm-size=16g \
     --userns=keep-id \
     -v "$MNEME_REPO:/workspace/mneme" \
     -v "$TTS_WORK:/work" \
     -w /workspace/mneme \
     -e HOME=/work/home \
     -e WORK_DIR=/work \
     -e HF_HOME=/work/hf_cache \
     -e PIP_CACHE_DIR=/work/pip_cache \
     -e HF_TOKEN="${HF_TOKEN:-}" \
     -e MDC_API_KEY="${MDC_API_KEY:-}" \
     mneme-tts-train sleep infinity
   ```
   *(Если запускаешь через rootful `sudo podman`, убери флаг `--userns=keep-id`. Если контейнер уже создан, `MDC_API_KEY` можно передать разово через `podman exec -e MDC_API_KEY="..." mneme-tts ...`.)*

4. **Запуск этапов внутри контейнера и управление:**
   ```bash
   # Интерактивная оболочка внутри контейнера (все этапы из раздела ниже можно гонять прямо там)
   podman exec -it mneme-tts bash

   # Или напрямую с хоста:
   podman exec mneme-tts tool/tts_train/run_pipeline.sh setup
   podman exec mneme-tts /work/venv/bin/pip install qwen-tts
   podman exec -e MDC_API_KEY="${MDC_API_KEY}" mneme-tts tool/tts_train/run_pipeline.sh prepare

   # Управление жизненным циклом
   podman ps
   podman stop mneme-tts
   podman start mneme-tts
   podman rm -f mneme-tts
   ```

---

## Миграция с v1 на v2

Если на диске уже лежат чекпоинты от прогона v1 (`dialogs` + `ruls`, `65/35` stress-dropout, `30k` шагов), **переименуй их до запуска `train-r1` / `train-r2`**, чтобы пайплайн v2 не продолжил обучение поверх старого состояния оптимизатора:

```bash
mv /work/runs/ru_r1 /work/runs/ru_r1_v1
mv /work/runs/ru_r2 /work/runs/ru_r2_v1
```

Локальные HF-снэпшоты (`dialogs`, `ruls`) и кэш аудио переиспользуются автоматически. После обновления выполни `prepare` → `pack` → `train-r1` → `train-r2`.

---

## Пошаговый запуск

Все команды выполняются из корня репозитория `mneme`.

### 1. Окружение (`setup`)
Клонирует [`ekremcet/neutts-mini-1-finetune`](https://github.com/ekremcet/neutts-mini-1-finetune) (MIT), создаёт venv и ставит зависимости:
```bash
tool/tts_train/run_pipeline.sh setup
```
Если планируешь этап синтетики стихов (`synth`), доустанови `qwen-tts`:
```bash
.tts_train_work/venv/bin/pip install qwen-tts
```

### 2. Подготовка данных (`prepare`)
По умолчанию (v2) готовятся `dialogs` (`DIALOGS_EMOTIONS=neutral,poem`, `OpenRAIL`) + `ruls` (~98 ч, PD/CC-BY-4.0) + `common_voice` (`CC0-1.0`):
- Если задан **`MDC_API_KEY`** — автоматически скачивается **Common Voice 28.0 Russian** (`cmxnw26pm00dh06mnrvfgbm1t`, сплит `validated` без `test.tsv`, до `MAX_CV_HOURS=60` ч) и кэшируется в `$WORK_DIR/downloads/`.
- Если архив уже скачан вручную — можно передать `CV_DIR=/work/downloads/common-voice-scripted-speech-28-0-russia-*.tar.gz` (или путь к распакованной папке `ru/`).
- Если не заданы ни `MDC_API_KEY`, ни `CV_DIR`, используется fallback HF-зеркало `CV_REPO=fsicoli/common_voice_17_0` (`CV_SPLITS=train,dev`).

```bash
MDC_API_KEY="mdc_..." tool/tts_train/run_pipeline.sh prepare
```
Полный чистый набор (дополнительно локальный `M-AILABS` из `https://ics.tau-ceti.space/data/Training/stt_tts/ru_RU.tgz` и held-out `fleurs_val`):
```bash
SOURCES=dialogs,ruls,common_voice,mailabs,fleurs_val \
MAILABS_DIR=/path/to/ru_RU \
MDC_API_KEY="mdc_..." \
tool/tts_train/run_pipeline.sh prepare
```
Для быстрого smoke-теста можно добавить `SKIP_RUACCENT=1`.
Повторный запуск `prepare` проверяет `pipeline_v == 2`, `sources`, `dialogs_emotions`, `cv_source`, `cv_splits` и `max_cv_hours` в `manifest_summary.json`, использует локальные кэши (`dialogs`, `ruls`, `downloads/mdc_*.tar.gz`), кэш по каждому источнику (`$WORK_DIR/data/cache/*.jsonl`), пропускает уже записанные аудиофайлы и пишет манифесты атомарно. Предобработка аудио и **RUAccent v2 `cascade`** автоматически распараллелена на несколько `spawn`-процессов по числу ядер CPU и доступной RAM (`PREPARE_WORKERS=0` — авто, `PREPARE_WORKERS=1` — однопроцессный режим с `RUACCENT_THREADS=4`). Для принудительной пересборки кэша задай `PREPARE_NO_CACHE=1`.

### 3. Gate 0 — аудит базовой модели и декодера (`audit`, ~10 мин)
**Обязательно выполни до долгого обучения!**
```bash
tool/tts_train/run_pipeline.sh audit
```
Проверь:
- `.tts_train_work/audit_ru.json`: должно быть `"byte_fallback": true`, `"unk_frac": 0.0`, запомни `recommended_r50` (дальше скрипт подхватывает его автоматически).
- Послушай `.tts_train_work/audit_wavs/*_recon.wav`: русские шипящие (`ж, ш, щ, ч`), `ы` и мягкие согласные должны звучать чисто. Если замороженный 10M `minidec` сильно мылит звук — сначала дообучи `minidec` отдельно, прежде чем тратить часы на backbone.

### 4. Синтетика стихов и коротких подсказок (`synth`, опционально, ~2–4 ч на 4090)
По умолчанию этап выключен (`SKIP_SYNTH=1`), чтобы сначала обучить модель на чистых живых записях (`dialogs` + `ruls` + `common_voice`). Чтобы включить синтетику, передай `SKIP_SYNTH=0` и путь к корпусу стихов (`.poetree/ru`, SQLite-база Mneme `.db` или `.txt`/`.jsonl`):
```bash
SKIP_SYNTH=0 POEMS_SOURCE=.poetree/ru tool/tts_train/run_pipeline.sh synth
```
Если `--poems-source` не задан, используется встроенный мини-набор классических строф (удобно для smoke-теста).

### 5. Выравнивание `MMS_FA` и упаковка шардов (`pack`, ~3–5 мин на 4090)
Упаковывает непрерывные 12.5 Hz латенты (`x_gt`) в компактные `.pt`-шарды (~4–8 GB на весь корпус). По умолчанию (`PACK_FAST=1`, `PACK_REUSE=1`) используется батчевый BF16 GPU-упаковщик `align_and_pack_fast.py` (`PACK_BATCH_SIZE=32`, сортировка по длине, 8 CPU-потоков предзагрузки FLAC + 4 потока CTC Viterbi, точный FP32 `VoiceEncoderPT` + авто-деление батча при OOM). При обновлении корпуса уже упакованные клипы с неизменным `(id, text, speaker_id, gender, source)` потоково переиспользуются из существующих шардов (`shard_*.pt` обновляются атомарно из `.pack_staging`, так что на GPU прогоняются только новые/изменённые клипы; для полной перепаковки без кэша задай `PACK_REUSE=0` или `FORCE=1`). Для отката к апстримному `align_and_pack.py` через `pack_parallel.py` задай `PACK_FAST=0 PACK_WORKERS=4`:
```bash
tool/tts_train/run_pipeline.sh pack
```
После успешного `pack` (если `minidec` прошёл Gate 0) сырые FLAC/WAV из `.tts_train_work/data/audio` при нехватке места можно архивировать или удалить.

### 6. Обучение Stage 1 (`train-r1`, ~1–2 ч на 4090)
Полный BF16 + EMA файнтьюн `37M minitts` с `--balanced-sampling --require-multi-clip --male-share 0.50`, `--ev-label-smoothing 0.0`, авто-весами источников (с `librivox_poetry`: `dialogs=0.15,librivox_poetry=0.25,ruls=0.35,common_voice=0.25`; переопределяется через `R1_SOURCE_WEIGHTS`) и режимом строгого соблюдения ударений `90/5/5` (`MNEME_STRESS_KEEP_PROB=0.90`, `MNEME_STRESS_PARTIAL_PROB=0.05`):
```bash
tool/tts_train/run_pipeline.sh train-r1
```
Полезные переопределения:
- `R1_STEPS=12000 R1_SAVE_EVERY=1000 R1_LR=2e-4 BATCH_SIZE=8 GRAD_ACCUM=4` (эффективный batch = 32; `PYTORCH_CUDA_ALLOC_CONF=expandable_segments:True` включён по умолчанию, чтобы избежать OOM на длинных клипах).
- `HF_REPO=<you>/<private-ckpt-repo>` — автозагрузка чекпоинтов в приватный HF-репозиторий.
- Можно также запускать `tool/tts_train/run_pipeline.sh all`: готовые этапы (`setup`, `prepare`, `audit`, `pack`, `soup`, `patch-runtime`, `select-refs`, `voices`, `eval`) пропускаются автоматически, а `train-r1`/`train-r2` продолжают с последнего сохранённого чекпоинта (`FORCE=1` принудительно перезапускает этапы).

### 7. Доводка Stage 2 (`train-r2`, ~20–35 мин на 4090)
Warm-start с **EMA-весами** (`backbone_fp32.safetensors`, fallback на `ema_state.pt` / `trainer.pt`) лучшего/последнего чекпоинта Stage 1, добавляет перцептивный loss `MiniDec` (`stft_weight=0.15`, `mel_weight=0.5`), `R2_STEPS=1500`, `R2_LR=3e-5` и смещает веса в пользу `Dialogs` + `LibriVox Poetry` (`dialogs=0.35,librivox_poetry=0.35,ruls=0.20,common_voice=0.10`; переопределяется через `R2_SOURCE_WEIGHTS`):
```bash
tool/tts_train/run_pipeline.sh train-r2
```
**За чем следить:** сравнивай `val ev` и `val flow`. Если `val ev` начинает расти после 1–3k шагов, а `val flow` падает — останови обучение раньше и возьми лучший по `val ev` чекпоинт для soup.

### 8. FP32 Weight Soup и экспорт Q8_0 GGUF (`soup`)
По умолчанию берёт последние EMA-чекпоинты (`backbone_fp32.safetensors`) из `ru_r1` и `ru_r2`:
```bash
tool/tts_train/run_pipeline.sh soup
```
При желании укажи конкретные чекпоинты:
```bash
CKPT1=.tts_train_work/runs/ru_r1/step_008000/backbone_fp32.safetensors \
CKPT2=.tts_train_work/runs/ru_r2/step_001000/backbone_fp32.safetensors \
SOUP_WEIGHTS=0.5,0.5 \
tool/tts_train/run_pipeline.sh soup
```
Готовый бандл появится в `.tts_train_work/release_ru/`.

### 9. Патч C++ рантайма и сборка wheel (`patch-runtime`)
Клонирует `neuphonic/neutts`, накатывает `patches/russian_normaliser.patch` (добавляет `language="ru"` с сохранением `\u0301`), собирает wheel и ставит его в venv:
```bash
tool/tts_train/run_pipeline.sh patch-runtime
```
Внутри Podman-контейнера wheel собирается нативно автоматически; на хосте по умолчанию используется `podman` (переопределяется через `WHEEL_BUILD_MODE=auto|native|podman|docker`).

### 10. Подбор поэтических референсов и запекание голосов (`select-refs`, `voices`)
`select-refs` отбирает из `train.jsonl` ровные утвердительные/поэтические референсы (без `?` в конце) для Masha / Dima / Sveta + топ чтецов `librivox_poetry` в `data/refs_poetry.jsonl`, а `voices` запекает постоянные `.mtv` файлы (~150 KB каждый):
```bash
tool/tts_train/run_pipeline.sh select-refs
tool/tts_train/run_pipeline.sh voices
```
После этого voice encoder (49 MB) клиенту Mneme **не нужен**.

### 11. Оценка Go/No-Go (`eval`)
По умолчанию многострочные строфы синтезируются двустишиями (`EVAL_CHUNK_LINES=2`, пауза `260 ms`) для ровной энергии и отсутствия затухания на 3–4 строке (отключается через `EVAL_CHUNK_LINES=0`):
```bash
tool/tts_train/run_pipeline.sh eval
```
Ожидаемые пороги:
- **Overall WER < 4.0%** (`GigaAM-v4 v4_rnnt` по умолчанию, с учётом удаления `\u0301` перед подсчётом WER);
- **0** тихих или обрывочных генераций;
- **0** скачков пола по F0 (`male_flips + female_flips == 0`);
- **Median CPU RTF < 0.15**;
- **Ручная слепая прослушка** омографов в `.tts_train_work/eval_wavs/homograph_stressed/` vs `homograph_unstressed/` (ожидаем ≥ 95% точных ударений, ≥ 98% с явным `\u0301`).

---

## Частые проблемы и решения

| Симптом | Причина | Решение |
|---|---|---|
| `Unsupported language 'ru'` | Стоит непатченный `neutts` wheel | Выполни `run_pipeline.sh patch-runtime` |
| Длинные стихотворения обрываются на полуслове | Занижен `r50` для UTF-8 byte fallback | Перепроверь `recommended_r50` в `audit_ru.json` и увеличь `R50=...` |
| Мужской голос на коротких подсказках уходит в женский F0 | Перекос M/F или одно-клиповые дикторы | Держи `--require-multi-clip --male-share 0.50 --drop-ref-p 0.05` и увеличь долю `synth_short_hint` |
| `normalize_ru_train_stress_dropout changed word count` | В кастомном нормализаторе изменилось число слов | Не раскрывай числа внутри `--custom-normalizer`; вся экспансия делается ДО `align_and_pack.py` |
| Ошибки `git apply` в `patch-runtime` | В `neuphonic/neutts` сдвинулись строки | Сверь 5 файлов по `patches/russian_normaliser.patch` (ориентир — `ekremcet/neutts-mini-1-finetune/patches/README.md`) |
| `OOM` при `train-r2` | Перцептивный `MiniDec` loss увеличивает память | Уменьши `BATCH_SIZE=16 GRAD_ACCUM=2` |
| Не хватает места на диске | Сохранены FLAC/WAV после упаковки шардов | Убедись, что `minidec` не требует дообучения, и перенеси `.tts_train_work/data/audio` на HDD |
