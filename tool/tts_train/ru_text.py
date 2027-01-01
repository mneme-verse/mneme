#!/usr/bin/env python3
"""Thin Russian text utilities wrapping MIT-licensed `RUNorm` and `RUAccent` for NeuTTS Mini 1.

Delegates contextual Russian normalization (numbers, ordinals, dates, money, units,
abbreviations, Latin) to `Den4ikAI/runorm` (MIT — code, data, and weights), and leaves
`MMS_FA` Cyrillic romanization to `uroman` (MIT, built into `align_and_pack.py --romanizer uroman`).

What stays here (~150 lines, Mneme-specific):
  - `convert_plus_stress_to_acute()` / `strip_stress_marks()` — RUAccent `+гласная` <-> `\\u0301`
  - `clean_ru_typography()` — NFC, smart quotes/dashes, poetic line-break pauses
  - `get_runorm()` / `normalize_ru_text()` / `normalize_ru_eval()` — `RUNorm` wrapper preserving `\\u0301`
  - `normalize_ru_train_stress_dropout()` — `--custom-normalizer` for `train_minitts.py`
  - `chunk_poem_for_tts()` — 2–4 line stanza chunker with `word_map` for 20 ms word timings

CRITICAL INVARIANT:
  `normalize_ru_train_stress_dropout()` runs *after* MMS_FA forced alignment inside
  `MiniTTSShardDataset.__getitem__`, which splits on whitespace and pairs words with
  precomputed `spans`. Therefore it MUST NEVER add, remove, or split words — it only
  toggles combining acute marks (`\\u0301`) across full / partial / plain modes
  controlled by `MNEME_STRESS_KEEP_PROB` and `MNEME_STRESS_PARTIAL_PROB`.
"""

from __future__ import annotations

import functools
import os
import random
import re
import unicodedata
from typing import Protocol

COMBINING_ACUTE = "\u0301"
RU_VOWELS_STR = "аеёиоуыэюяАЕЁИОУЫЭЮЯ"

# Converts RUAccent `+гласная` (e.g. `зам+ок`, `+очень`) into `гласная\u0301`.
_PLUS_STRESS_RE = re.compile(rf"\+([{RU_VOWELS_STR}])")
_NEEDS_RUNORM_RE = re.compile(r"[\d%₽$€£№°§/\\]|(?<!\w)[а-яё]{1,4}\.")
_ALLOWED_CHARS_RE = re.compile(
    rf"[^А-Яа-яЁё{COMBINING_ACUTE}a-zA-Z0-9\s.,!?;:\-'\"]+"
)
_MULTISPACE_RE = re.compile(r"[ \t\r\f\v]+")
_MULTI_PUNCT_RE = re.compile(r"([,;:])\s*\1+")
_SPACE_BEFORE_PUNCT_RE = re.compile(r"\s+([.,!?;:])")


class TextNormalizer(Protocol):
    def norm(self, text: str) -> str: ...


_RUNORM_CACHE: dict[str, TextNormalizer | None] = {}


def get_runorm(model: str | None = None) -> TextNormalizer | None:
    """Lazily initialize and cache a `RUNorm` instance.

    Args:
        model: `"base"` (default, max quality ONNX), `"lite"` (15.4 MB INT8 NumPy),
            `"rules"` (no ML weights), or `"none"` (disable RUNorm).
            Falls back to `RUNORM_MODEL` env var, then `"base"`.
    """
    mode = (model or os.environ.get("RUNORM_MODEL", "base")).strip().lower()
    if mode in ("none", "off", "0", "false"):
        return None
    if mode in _RUNORM_CACHE:
        return _RUNORM_CACHE[mode]

    from runorm import RUNorm

    policy = {
        "omit_one_thousand": True,
        "decimal_style": "full",
        "acronyms": "keep",
    }
    # Keep RUNorm off the process-global ONNX Runtime thread pool so other ORT
    # sessions in the same process (e.g. RUAccent v2) don't fail with
    # "use_per_session_threads must be false when using a global thread pool".
    if mode == "rules":
        instance: TextNormalizer = RUNorm(ml=False, policy=policy, ort_pool=False)
    elif mode in ("lite", "small"):
        instance = RUNorm(model="lite", policy=policy, ort_pool=False)
    elif mode in ("base", "big"):
        instance = RUNorm(model="base", policy=policy, ort_pool=False)
    else:
        raise ValueError(f"Unknown RUNorm model {mode!r}; expected 'base', 'lite', 'rules', or 'none'")

    _RUNORM_CACHE[mode] = instance
    return instance


def convert_plus_stress_to_acute(text: str) -> str:
    """Convert RUAccent `+vowel` stress marks to Unicode combining acute (`\\u0301`).

    Examples:
        `зам+ок` -> `замо́к`
        `з+амок` -> `за́мок`
        `+очень` -> `о́чень`
        `2+2`    -> `2+2` (unchanged)
    """
    return _PLUS_STRESS_RE.sub(lambda m: m.group(1) + COMBINING_ACUTE, text)


def strip_stress_marks(text: str) -> str:
    """Remove combining acute (`\\u0301`) and RUAccent `+vowel` marks, preserving `ё`/`Ё`."""
    t = _PLUS_STRESS_RE.sub(r"\1", text)
    return t.replace(COMBINING_ACUTE, "")


def clean_ru_typography(text: str, *, newline_pause: str | None = ", ") -> str:
    """Normalize Unicode NFC, quotes, dashes, and poetic line breaks without losing `ё` or `\\u0301`."""
    t = unicodedata.normalize("NFC", text)
    t = (
        t.replace("\u00a0", " ")
        .replace("\u2018", "'")
        .replace("\u2019", "'")
        .replace("\u201c", '"')
        .replace("\u201d", '"')
        .replace("«", '"')
        .replace("»", '"')
        .replace("„", '"')
        .replace("“", '"')
        .replace("”", '"')
        .replace("…", "...")
        .replace("—", ", ")
        .replace("–", ", ")
    )
    t = t.replace('"', "")

    if newline_pause is not None:
        lines = [ln.strip() for ln in t.splitlines() if ln.strip()]
        if len(lines) > 1:
            joined: list[str] = []
            for i, ln in enumerate(lines):
                if i > 0 and not joined[-1].endswith((".", "!", "?", ",", ";", ":")):
                    joined[-1] = joined[-1] + newline_pause.rstrip()
                joined.append(ln)
            t = " ".join(joined)
        elif lines:
            t = lines[0]
        else:
            t = ""
    return t


def _finalize_ru_surface(text: str, *, keep_stress: bool) -> str:
    t = convert_plus_stress_to_acute(text)
    if not keep_stress:
        t = strip_stress_marks(t)
    t = _ALLOWED_CHARS_RE.sub(" ", t)
    t = _SPACE_BEFORE_PUNCT_RE.sub(r"\1", t)
    t = _MULTI_PUNCT_RE.sub(r"\1", t)
    t = _MULTISPACE_RE.sub(" ", t).strip()
    return t


def _restore_word_stress(stressed_src: str, normalized_dst: str) -> str:
    """Re-apply explicit `\\u0301` marks from `stressed_src` onto matching words in `normalized_dst`.

    Uses an ordered queue per bare word so homographs (e.g. `за́мок ... замо́к`) keep
    their distinct stress positions.
    """
    queues: dict[str, list[str]] = {}
    for tok in re.findall(rf"[А-Яа-яЁё{COMBINING_ACUTE}]+", stressed_src):
        bare = strip_stress_marks(tok).lower()
        queues.setdefault(bare, []).append(tok.lower() if COMBINING_ACUTE in tok else "")
    if not any(any(v) for v in queues.values()):
        return normalized_dst

    def _repl(match: re.Match[str]) -> str:
        word = match.group(0)
        key = word.lower()
        q = queues.get(key)
        if not q:
            return word
        target = q.pop(0)
        if not target:
            return word
        if word[0].isupper():
            return target[0].upper() + target[1:]
        return target

    return re.sub(r"[А-Яа-яЁё]+", _repl, normalized_dst)


def normalize_ru_text(
    text: str,
    *,
    keep_stress: bool = True,
    newline_pause: str = ", ",
    normalizer: TextNormalizer | None = None,
    use_runorm: bool = True,
) -> str:
    """Normalize Russian text via `RUNorm` while preserving `ё`/`Ё` and explicit `\\u0301` stress marks."""
    t = clean_ru_typography(text, newline_pause=newline_pause)
    if not t:
        return ""

    t = convert_plus_stress_to_acute(t)
    has_stress = COMBINING_ACUTE in t

    bare_for_check = strip_stress_marks(t) if has_stress else t
    if use_runorm and (not has_stress or _NEEDS_RUNORM_RE.search(bare_for_check)):
        rn = normalizer if normalizer is not None else get_runorm()
        if rn is not None:
            normed = str(rn.norm(bare_for_check))
            t = _restore_word_stress(t, normed) if has_stress else normed

    return _finalize_ru_surface(t, keep_stress=keep_stress)


def normalize_ru_eval(text: str, *, normalizer: TextNormalizer | None = None) -> str:
    """Deterministic inference-time normalizer using `RUNorm` and preserving `\\u0301` marks."""
    return normalize_ru_text(
        text,
        keep_stress=True,
        newline_pause=", ",
        normalizer=normalizer,
        use_runorm=True,
    )


def _apply_partial_stress_dropout(text: str) -> str:
    """Strip combining acute (`\\u0301`) from a random subset of stressed words.

    Preserves exact whitespace delimiters, word count, punctuation, and `ё`/`Ё`.
    When two or more stressed words exist, guarantees at least one stays stressed
    and at least one becomes plain so every partial utterance mixes both styles.
    """
    parts = re.split(r"(\s+)", text)
    stressed_idxs = [
        i for i, tok in enumerate(parts)
        if tok and not tok.isspace() and COMBINING_ACUTE in tok
    ]
    if not stressed_idxs:
        return text

    p_word = random.uniform(0.25, 0.55)
    keep_mask = [random.random() < p_word for _ in stressed_idxs]
    if len(stressed_idxs) >= 2:
        if not any(keep_mask):
            keep_mask[random.randrange(len(stressed_idxs))] = True
        elif all(keep_mask):
            keep_mask[random.randrange(len(stressed_idxs))] = False

    for idx, keep in zip(stressed_idxs, keep_mask):
        if not keep:
            parts[idx] = parts[idx].replace(COMBINING_ACUTE, "")
    return "".join(parts)


def normalize_ru_train_stress_dropout(text: str) -> str:
    """Pluggable `--custom-normalizer` for `ekremcet/neutts-mini-1-finetune/src/train_minitts.py`.

    Uses a 3-mode schedule (default 40% full / 20% partial / 40% plain):
      - `MNEME_STRESS_KEEP_PROB` (default `0.40`): probability of keeping all `\\u0301` marks.
      - `MNEME_STRESS_PARTIAL_PROB` (default `min(0.20, 1 - keep_prob)`, or `0.0` when
        `keep_prob <= 0.0` or `keep_prob >= 1.0` and unset): probability of keeping `\\u0301`
        on a random 25%–55% subset of stressed words.
      - Remaining probability: strips all `\\u0301` marks.

    ALWAYS preserves `ё`/`Ё` and exact whitespace-delimited word count (required by
    `spans` alignment).
    """
    keep_prob = float(os.environ.get("MNEME_STRESS_KEEP_PROB", "0.40"))
    partial_env = os.environ.get("MNEME_STRESS_PARTIAL_PROB")
    if partial_env is None or partial_env.strip() == "":
        if keep_prob <= 0.0 or keep_prob >= 1.0:
            partial_prob = 0.0
        else:
            partial_prob = min(0.20, max(0.0, 1.0 - keep_prob))
    else:
        partial_prob = float(partial_env)
        partial_prob = max(0.0, min(partial_prob, max(0.0, 1.0 - max(0.0, keep_prob))))

    r = random.random()
    if r < keep_prob:
        out = text
    elif r < keep_prob + partial_prob:
        out = _apply_partial_stress_dropout(text)
    else:
        out = strip_stress_marks(text)

    if len(out.split()) != len(text.split()):
        raise RuntimeError(
            "normalize_ru_train_stress_dropout changed word count: "
            f"{len(text.split())} -> {len(out.split())} for {text!r}"
        )
    return out


def chunk_poem_for_tts(
    poem_text: str,
    max_lines: int = 4,
    max_words: int = 32,
    *,
    normalizer: TextNormalizer | None = None,
    use_runorm: bool = False,
) -> list[dict]:
    """Split a poem into stanza/line chunks (2–4 lines, <= `max_words`) for NeuTTS Mini 1.

    Each returned dict has:
      - `chunk_index`: 0-based chunk index
      - `text_display`: original lines joined with `\\n`
      - `text_tts`: normalized text suitable for synthesis (with poetic line pauses)
      - `word_map`: list of `{"line": int, "word": int, "orig": str}` mapping each
        whitespace word in `text_display` back to the poem's 0-based `(line, word)` coordinates.
    """
    raw_lines = poem_text.replace("\r\n", "\n").replace("\r", "\n").split("\n")

    stanzas: list[list[tuple[int, str]]] = []
    current: list[tuple[int, str]] = []
    for line_idx, raw in enumerate(raw_lines):
        stripped = raw.strip()
        if not stripped:
            if current:
                stanzas.append(current)
                current = []
        else:
            current.append((line_idx, stripped))
    if current:
        stanzas.append(current)

    chunks: list[dict] = []
    for stanza in stanzas:
        group: list[tuple[int, str]] = []
        group_words = 0
        for line_idx, line_text in stanza:
            n_words = len(line_text.split())
            if group and (len(group) >= max_lines or group_words + n_words > max_words):
                chunks.append(_build_poem_chunk(len(chunks), group, normalizer=normalizer, use_runorm=use_runorm))
                group = []
                group_words = 0
            group.append((line_idx, line_text))
            group_words += n_words
        if group:
            chunks.append(_build_poem_chunk(len(chunks), group, normalizer=normalizer, use_runorm=use_runorm))

    return chunks


def _build_poem_chunk(
    chunk_index: int,
    group: list[tuple[int, str]],
    *,
    normalizer: TextNormalizer | None = None,
    use_runorm: bool = False,
) -> dict:
    text_display = "\n".join(line_text for _, line_text in group)
    word_map: list[dict] = []
    for line_idx, line_text in group:
        for word_idx, tok in enumerate(line_text.split()):
            word_map.append({"line": line_idx, "word": word_idx, "orig": tok})
    text_tts = normalize_ru_text(
        text_display,
        keep_stress=True,
        newline_pause=", ",
        normalizer=normalizer,
        use_runorm=use_runorm,
    )
    return {
        "chunk_index": chunk_index,
        "text_display": text_display,
        "text_tts": text_tts,
        "word_map": word_map,
    }


_UROMAN_INSTANCE = None
_UROMAN_PROBED = False

_RU_LATIN_FALLBACK = {
    "а": "a", "б": "b", "в": "v", "г": "g", "д": "d", "е": "e", "ё": "yo",
    "ж": "zh", "з": "z", "и": "i", "й": "y", "к": "k", "л": "l", "м": "m",
    "н": "n", "о": "o", "п": "p", "р": "r", "с": "s", "т": "t", "у": "u",
    "ф": "f", "х": "kh", "ц": "ts", "ч": "ch", "ш": "sh", "щ": "shch",
    "ъ": "", "ы": "y", "ь": "", "э": "e", "ю": "yu", "я": "ya",
}
_MMS_FA_CLEAN_RE = re.compile(r"[^a-z'*]+")


def _get_uroman():
    global _UROMAN_INSTANCE, _UROMAN_PROBED
    if _UROMAN_PROBED:
        return _UROMAN_INSTANCE
    _UROMAN_PROBED = True
    try:
        import uroman as ur

        _UROMAN_INSTANCE = ur.Uroman()
    except Exception:
        _UROMAN_INSTANCE = None
    return _UROMAN_INSTANCE


@functools.lru_cache(maxsize=250_000)
def _romanize_bare_lower(bare_lower: str) -> str:
    ur = _get_uroman()
    if ur is not None:
        raw = str(ur.romanize_string(bare_lower)).lower()
    else:
        raw = "".join(_RU_LATIN_FALLBACK.get(ch, ch) for ch in bare_lower)
    raw = raw.replace("\u2018", "'").replace("\u2019", "'")
    return _MMS_FA_CLEAN_RE.sub("", raw)


def romanize_ru_for_mms_fa(word: str) -> str:
    """Cached word-level Russian romanizer for `align_and_pack.py --custom-romanizer`.

    Strips `\\u0301` stress marks and lowercases before caching so stressed/unstressed
    and capitalized variants share one `uroman` lookup (~15-20x faster across large corpora).
    """
    key = strip_stress_marks(word).strip().lower()
    if not key:
        return ""
    return _romanize_bare_lower(key)
