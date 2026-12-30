"""Deterministic text & error perturbations for Mneme boosting calibration.

Provides:
- Automated perturbed-reference generators for Layer 1 (real human speech):
  - phonetic/orthographic close word substitution (substitution_phonetic)
  - 1-character preposition insertion/deletion (preposition_mutate)
  - acoustically distinct word substitution (substitution_random)
- Controlled TTS-spoken error mutators for Layer 2 (Mneme poems + local TTS):
  - phonetic/rhyme/neighbor substitution, word skip, preposition skip, stumble
"""

from __future__ import annotations

import random
import re
from dataclasses import dataclass
from typing import Dict, List, Sequence, Tuple

WORD_RE = re.compile(r"[\w']+", re.UNICODE)

SHORT_PREPOSITIONS: Dict[str, Tuple[str, ...]] = {
    "ru": ("в", "с", "к", "у", "о", "и", "а"),
    "en": ("a", "i", "in", "on", "of", "to"),
    "fr": ("à", "y", "a", "et", "de", "en"),
}

SINGLE_CHAR_PREPOSITIONS: Dict[str, Tuple[str, ...]] = {
    "ru": ("в", "с", "к", "у", "о", "и", "а"),
    "en": ("a", "i"),
    "fr": ("à", "y"),
}

_CYR_VOWELS = set("аеёиоуыэюя")
_LAT_VOWELS = set("aeiouy")


def normalize_key(word: str) -> str:
    """Matches Mneme's normalized comparison key for simple Python deduplication."""
    w = word.lower().replace("ё", "е").replace("’", "'").replace("‘", "'").replace("ʼ", "'")
    return w


def tokenize_with_spans(text: str) -> List[Tuple[str, int, int]]:
    return [(m.group(0), m.start(), m.end()) for m in WORD_RE.finditer(text)]


def _replace_spans(text: str, replacements: Dict[int, str], spans: Sequence[Tuple[str, int, int]]) -> str:
    parts: List[str] = []
    cursor = 0
    for idx, (_surf, start, end) in enumerate(spans):
        parts.append(text[cursor:start])
        if idx in replacements:
            rep = replacements[idx]
            if rep:
                parts.append(rep)
        else:
            parts.append(text[start:end])
        cursor = end
    parts.append(text[cursor:])
    out = "".join(parts)
    out = re.sub(r"[ \t]{2,}", " ", out)
    out = re.sub(r"\s+([,.;:!?])", r"\1", out)
    return out.strip()


def phonetic_skeleton(word: str, language: str) -> str:
    w = normalize_key(word)
    vowels = _CYR_VOWELS if language == "ru" else _LAT_VOWELS
    # Collapse voiced/voiceless pairs common in poetic/ASR confusions.
    if language == "ru":
        trans = str.maketrans("бпдтгквфзсжшщ", "ппттккффссшшш")
    else:
        trans = str.maketrans("bpdtgkfvzs", "ppttkkffss")
    w = w.translate(trans)
    cons = "".join(ch for ch in w if ch not in vowels and ch.isalpha())
    return cons


def edit_distance(a: str, b: str, max_dist: int = 3) -> int:
    if abs(len(a) - len(b)) > max_dist:
        return max_dist + 1
    prev = list(range(len(b) + 1))
    for i, ca in enumerate(a, 1):
        curr = [i] + [0] * len(b)
        row_min = i
        for j, cb in enumerate(b, 1):
            cost = 0 if ca == cb else 1
            curr[j] = min(prev[j] + 1, curr[j - 1] + 1, prev[j - 1] + cost)
            if curr[j] < row_min:
                row_min = curr[j]
        if row_min > max_dist:
            return max_dist + 1
        prev = curr
    return prev[-1]


def build_vocab_index(texts: Sequence[str], language: str) -> Dict[str, List[str]]:
    """Builds a lightweight index mapping length and phonetic skeleton -> unique words."""
    words: Dict[str, str] = {}
    for text in texts:
        for tok, _, _ in tokenize_with_spans(text):
            low = tok.lower()
            key = normalize_key(low)
            if len(key) >= 3 and key.isalpha() and key not in words:
                words[key] = low
    by_skel: Dict[str, List[str]] = {}
    by_len: Dict[int, List[str]] = {}
    for key, low in sorted(words.items()):
        skel = phonetic_skeleton(key, language)
        if skel:
            by_skel.setdefault(skel, []).append(low)
        by_len.setdefault(len(key), []).append(low)
    return {"all": sorted(words.values()), "by_skel": by_skel, "by_len": by_len}  # type: ignore[dict-item]


def _match_case(src: str, rep: str) -> str:
    if src.isupper() and len(src) > 1:
        return rep.upper()
    if src[:1].isupper():
        return rep[:1].upper() + rep[1:]
    return rep


def _find_phonetic_distractor(word: str, language: str, vocab_index: Dict, rng: random.Random) -> str | None:
    key = normalize_key(word)
    by_skel = vocab_index.get("by_skel", {})
    by_len = vocab_index.get("by_len", {})
    skel = phonetic_skeleton(key, language)

    candidates: List[str] = []
    # Prefer same consonant skeleton (classic minimal pairs / confusions).
    for cand in by_skel.get(skel, []):
        if normalize_key(cand) != key and abs(len(cand) - len(word)) <= 2:
            candidates.append(cand)
    if not candidates:
        # Fallback: edit distance 1..2 among similar-length words.
        pool: List[str] = []
        for ln in (len(key) - 1, len(key), len(key) + 1):
            pool.extend(by_len.get(ln, []))
        sample = pool if len(pool) <= 250 else rng.sample(pool, 250)
        for cand in sample:
            ck = normalize_key(cand)
            if ck == key:
                continue
            d = edit_distance(key, ck, max_dist=2)
            if 1 <= d <= 2 and ck[:1] == key[:1]:
                candidates.append(cand)
    if not candidates:
        # Second fallback: any edit distance 1..2 in same-length bucket.
        for ln in (len(key), len(key) - 1, len(key) + 1):
            for cand in by_len.get(ln, [])[:200]:
                ck = normalize_key(cand)
                if ck != key and edit_distance(key, ck, max_dist=2) <= 2:
                    candidates.append(cand)
            if candidates:
                break
    if not candidates:
        return None
    return _match_case(word, rng.choice(candidates))


def _find_distinct_distractor(word: str, language: str, vocab_index: Dict, rng: random.Random) -> str | None:
    key = normalize_key(word)
    by_len = vocab_index.get("by_len", {})
    pool: List[str] = []
    for ln in (len(key), max(4, len(key) - 1), len(key) + 1):
        pool.extend(by_len.get(ln, []))
    if not pool:
        pool = vocab_index.get("all", [])
    if not pool:
        return None
    for _ in range(30):
        cand = rng.choice(pool)
        ck = normalize_key(cand)
        if ck != key and edit_distance(key, ck, max_dist=3) >= 3 and ck[:2] != key[:2]:
            return _match_case(word, cand)
    return None


@dataclass
class MutationResult:
    text: str
    error_type: str
    mutated_positions: List[int]
    original_words: List[str]
    replacement_words: List[str]


def perturb_reference_phonetic(
    reference_text: str,
    language: str,
    vocab_index: Dict,
    rng: random.Random,
    max_edits: int = 2,
) -> MutationResult | None:
    """Replaces 1-2 content words (len >= 4) with phonetically close distractors."""
    spans = tokenize_with_spans(reference_text)
    eligible = [i for i, (tok, _, _) in enumerate(spans) if len(normalize_key(tok)) >= 4 and tok.isalpha()]
    if not eligible:
        return None
    rng.shuffle(eligible)
    n_target = min(len(eligible), 1 if len(eligible) < 5 else rng.randint(1, max_edits))
    reps: Dict[int, str] = {}
    origs: List[str] = []
    new_words: List[str] = []
    pos: List[int] = []
    for idx in eligible:
        if len(reps) >= n_target:
            break
        tok = spans[idx][0]
        dist = _find_phonetic_distractor(tok, language, vocab_index, rng)
        if dist is not None:
            reps[idx] = dist
            pos.append(idx)
            origs.append(tok)
            new_words.append(dist)
    if not reps:
        return None
    return MutationResult(
        text=_replace_spans(reference_text, reps, spans),
        error_type="substitution_phonetic",
        mutated_positions=pos,
        original_words=origs,
        replacement_words=new_words,
    )


def perturb_reference_random(
    reference_text: str,
    language: str,
    vocab_index: Dict,
    rng: random.Random,
    max_edits: int = 2,
) -> MutationResult | None:
    """Replaces 1-2 content words with acoustically distinct vocabulary words."""
    spans = tokenize_with_spans(reference_text)
    eligible = [i for i, (tok, _, _) in enumerate(spans) if len(normalize_key(tok)) >= 4 and tok.isalpha()]
    if not eligible:
        return None
    rng.shuffle(eligible)
    n_target = min(len(eligible), 1 if len(eligible) < 5 else rng.randint(1, max_edits))
    reps: Dict[int, str] = {}
    origs: List[str] = []
    new_words: List[str] = []
    pos: List[int] = []
    for idx in eligible:
        if len(reps) >= n_target:
            break
        tok = spans[idx][0]
        dist = _find_distinct_distractor(tok, language, vocab_index, rng)
        if dist is not None:
            reps[idx] = dist
            pos.append(idx)
            origs.append(tok)
            new_words.append(dist)
    if not reps:
        return None
    return MutationResult(
        text=_replace_spans(reference_text, reps, spans),
        error_type="substitution_random",
        mutated_positions=pos,
        original_words=origs,
        replacement_words=new_words,
    )


def perturb_reference_preposition(
    reference_text: str,
    language: str,
    rng: random.Random,
    max_edits: int = 2,
) -> MutationResult | None:
    """Inserts or deletes 1-2 short/single-letter prepositions."""
    preps = SINGLE_CHAR_PREPOSITIONS.get(language, SHORT_PREPOSITIONS.get(language, ()))
    if not preps:
        return None
    spans = tokenize_with_spans(reference_text)
    if len(spans) < 3:
        return None
    prep_set = set(preps)
    existing_prep_idxs = [i for i, (tok, _, _) in enumerate(spans) if normalize_key(tok) in prep_set]
    do_delete = bool(existing_prep_idxs) and (rng.random() < 0.5)
    if do_delete:
        rng.shuffle(existing_prep_idxs)
        chosen = existing_prep_idxs[: min(max_edits, len(existing_prep_idxs))]
        reps: Dict[int, str] = {idx: "" for idx in chosen}
        return MutationResult(
            text=_replace_spans(reference_text, reps, spans),
            error_type="preposition_mutate",
            mutated_positions=sorted(chosen),
            original_words=[spans[i][0] for i in sorted(chosen)],
            replacement_words=["" for _ in chosen],
        )
    # Insert a short preposition before 1-2 content words not already preceded by one.
    eligible = [
        i
        for i, (tok, _, _) in enumerate(spans)
        if i > 0
        and len(normalize_key(tok)) >= 3
        and normalize_key(spans[i - 1][0]) not in prep_set
    ]
    if not eligible:
        return None
    rng.shuffle(eligible)
    chosen = sorted(eligible[: min(max_edits, len(eligible))])
    reps = {}
    inserted: List[str] = []
    for idx in chosen:
        p = rng.choice(preps)
        reps[idx] = f"{p} {spans[idx][0]}"
        inserted.append(p)
    return MutationResult(
        text=_replace_spans(reference_text, reps, spans),
        error_type="preposition_mutate",
        mutated_positions=chosen,
        original_words=["" for _ in chosen],
        replacement_words=inserted,
    )


def mutate_spoken_tts_text(
    reference_text: str,
    language: str,
    vocab_index: Dict,
    rng: random.Random,
    error_kind: str,
) -> MutationResult | None:
    """Produces erroneous text for TTS to speak while keeping reference_text true."""
    spans = tokenize_with_spans(reference_text)
    if len(spans) < 5:
        return None
    if error_kind == "substitution_phonetic":
        return perturb_reference_phonetic(reference_text, language, vocab_index, rng, max_edits=2)
    if error_kind == "substitution_random":
        return perturb_reference_random(reference_text, language, vocab_index, rng, max_edits=1)
    if error_kind == "preposition_delete":
        preps = set(SHORT_PREPOSITIONS.get(language, ()))
        idxs = [i for i, (tok, _, _) in enumerate(spans) if normalize_key(tok) in preps]
        if not idxs:
            return None
        chosen = rng.choice(idxs)
        return MutationResult(
            text=_replace_spans(reference_text, {chosen: ""}, spans),
            error_type="preposition_delete",
            mutated_positions=[chosen],
            original_words=[spans[chosen][0]],
            replacement_words=[""],
        )
    if error_kind == "word_skip":
        eligible = [i for i, (tok, _, _) in enumerate(spans) if 1 <= i < len(spans) - 1 and len(tok) >= 3]
        if not eligible:
            return None
        chosen = rng.choice(eligible)
        return MutationResult(
            text=_replace_spans(reference_text, {chosen: ""}, spans),
            error_type="word_skip",
            mutated_positions=[chosen],
            original_words=[spans[chosen][0]],
            replacement_words=[""],
        )
    if error_kind == "stumble_restart":
        eligible = [i for i, (tok, _, _) in enumerate(spans) if len(tok) >= 4]
        if not eligible:
            return None
        chosen = rng.choice(eligible)
        tok = spans[chosen][0]
        return MutationResult(
            text=_replace_spans(reference_text, {chosen: f"{tok}, {tok.lower()}"}, spans),
            error_type="stumble_restart",
            mutated_positions=[chosen],
            original_words=[tok],
            replacement_words=[f"{tok} {tok.lower()}"],
        )
    return None
