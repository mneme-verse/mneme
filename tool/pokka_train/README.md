# Дообучение Pokka 1.1 / 1.2 (91M Mini / 421M Flagship) для русской поэзии

Пайплайн дообучает **`bgub/pokka`** (`Apache-2.0`, runtime `pokka-tts>=1.2.0` с zero-retrain word timestamps и Web WASM) на уже собранном корпусе Mneme (`/work/data/{train,val}.jsonl`) для выразительного чтения русских стихов с соблюдением явных ударений (`\u0301`).

## Лицензионная чистота
- **Код, веса Pokka 1.1, Pokka Vocos, фронтенд:** `Apache-2.0`.
- **Кодек Kyutai Mimi и базовые русские пресеты (`ru`, `ru-f`):** `CC-BY-4.0`.
- **Корпус обучения (`PURE_PERMISSIVE=1`, включено по умолчанию):**
  - `librivox_poetry` (36.1 ч) — Public Domain / `CC0-1.0` (вес семплинга **45%**).
  - `ruls` (86.7 ч) — Public Domain / `Apache-2.0` (вес **30%**).
  - `common_voice` (57.9 ч) — `CC0-1.0` (вес **25%**).
  - `dialogs` (`OpenRAIL`) исключён по умолчанию, чтобы итоговые веса оставались строго `Apache-2.0` / `CC-BY-4.0` / `CC0` / PD без ограничений App Store / Google Play.

## Что сохраняется при дообучении
1. **B=1 single-pass parity (`cfg=1.0`):** `text_dropout=0.0`, `voice_dropout=0.0` (релизные веса Pokka 1.1 уже дистиллированы в один проход).
2. **Совместимость с `pokka-vocos`:** `emb_mean`, `emb_std`, `bos_emb` заморожены (`update_stats=False`), поэтому стриминговый Q8 вокодер работает без переобучения.
3. **Устойчивый EOS:** `eos_pos_weight=8.0`, `eos_loss_weight=0.15` + точный `+1` хвост (`mask[:, T] = False`), без обрывов и затухания.
4. **Явные ударения `\u0301` (85/10/5):** обучение использует атомарные токены ударных гласных Pokka v5 (`а́ е́ и́ о́ у́ ы́ э́ ю́ я́`) + патч [`pokka_ru_explicit_stress.patch`](patches/pokka_ru_explicit_stress.patch) для `rust/pokka-core/src/frontend.rs` (также корректно выставляет `WordSpan` для синхронной подсветки слов в v1.2.0!).

## Быстрый старт (RTX 4090, контейнер `mneme-tts`)

### 1. Установка и скачивание весов (~1–2 мин)
```bash
podman exec mneme-tts tool/pokka_train/run_pokka.sh setup
```

### 2. Кодирование Mimi-шардов в FP32 без TF32 (~10–15 мин для 180 ч)
```bash
podman exec mneme-tts tool/pokka_train/run_pokka.sh encode
```
Шарды инкрементальные (`/work/pokka_shards/{train,val}`) — при перезапуске уже закодированные клипы пропускаются. Одновременно собираются `.npz`-пакеты лучших мужских и женских чтецов из `librivox_poetry`.

### 3. (Опционально, ~5 мин) Быстрый тест: оптимизация 8.4 КБ поэтических голосов ДО дообучения весов
```bash
podman exec mneme-tts tool/pokka_train/run_pokka.sh optimize-voices
podman exec mneme-tts tool/pokka_train/run_pokka.sh preview
```
Готовые превью появятся в `/work/pokka_preview_mini/`.

### 4. Полное дообучение + поэтические голоса + экспорт Q8 и Web WASM + оценка GigaAM-v4
```bash
# Pokka Mini 91M (~162 МБ Q8 / ~143 МБ Web WASM, ~40x RT на CPU): ~1.5–2 часа на RTX 4090
podman exec mneme-tts tool/pokka_train/run_pokka.sh all

# Или флагман Pokka 421M (~497 МБ Q8, ~10x RT на CPU):
podman exec -e VARIANT=pokka mneme-tts tool/pokka_train/run_pokka.sh all
```

## Полезные флаги
- `STEPS=6000` (можно увеличить до `10000` или остановиться раньше — `best/model.safetensors` обновляется на каждой валидации).
- `SOURCE_WEIGHTS="librivox_poetry=0.50,ruls=0.30,common_voice=0.20"` — доля поэтических чтецов в батчах.
- `JOINT_VOICE_OPT=1` — совместная оптимизация 8.4 КБ пресетов сразу под Mini 91M и Flagship 421M.
- `BUILD_RUST_PATCH=1` — пересобрать локальный `pokka_rs` wheel с патчем явных `\u0301` (если установлены `cargo` и `maturin`).
- `PREVIEW_BUNDLE=/work/release_pokka_ru_mini` — послушать превью любого экспортированного бандла.
