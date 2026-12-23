#!/usr/bin/env python3
"""Exports a static embedding model (MNE1) and builds poem vector indexes (MNV1).

Binary formats match Dart readers byte-for-byte:
- `lib/search/static_embedder.dart` (MNE1)
- `lib/search/vector_index.dart` (MNV1)

Examples:
    # Export shared multilingual 256d int8 model from HuggingFace
    python3 tool/build_vectors.py --export-model \
        --model-id hotchpotch/bekko-static-embedding-v1 \
        --dims 256 --vocab-limit 100000 \
        --model-out assets/database/emb-bekko-multi-256d-int8.bin.gz

    # Build vector index for Russian and English corpora
    python3 tool/build_vectors.py \
        --model-file assets/database/emb-bekko-multi-256d-int8.bin.gz \
        --db-dir assets/database --languages ru,en \
        --update-manifest assets/database/manifest.json
"""

from __future__ import annotations

import argparse
import gzip
import hashlib
import json
import math
import os
import sqlite3
import struct
import sys
import tempfile
import unicodedata
import urllib.request
from pathlib import Path
from typing import Iterable, Sequence

try:
    import numpy as _np  # type: ignore[import-not-found]
except ImportError:
    _np = None

MNE1_MAGIC = b"MNE1"
MNE1_VERSION = 1
MNE1_FLAG_LOWERCASE = 1
MNE1_FLAG_STRIP_ACCENTS = 2

MNV1_MAGIC = b"MNV1"
MNV1_VERSION = 1
MNV1_FLAG_HAS_INT8 = 1

DEFAULT_MODEL_ID = "hotchpotch/bekko-static-embedding-v1"
DEFAULT_MODEL_FILENAME = "emb-bekko-multi-256d-int8.bin.gz"


def _align4(value: int) -> int:
    return (value + 3) & ~3


def _sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def _is_target_script_token(token: str) -> bool:
    """Prioritizes ASCII, Latin-Extended, and Cyrillic tokens for PoeTree."""
    core = token[2:] if token.startswith("##") else token
    if not core:
        return False
    for ch in core:
        cp = ord(ch)
        if cp <= 0x024F:  # Basic Latin + Latin-1 + Latin Extended A/B
            continue
        if 0x0400 <= cp <= 0x052F:  # Cyrillic + Supplement
            continue
        if 0x1E00 <= cp <= 0x1EFF:  # Latin Extended Additional
            continue
        if 0x2000 <= cp <= 0x206F:  # General punctuation
            continue
        return False
    return True


def _is_punctuation(ch: str) -> bool:
    cp = ord(ch)
    if (33 <= cp <= 47) or (58 <= cp <= 64) or (91 <= cp <= 96) or (123 <= cp <= 126):
        return True
    if cp < 128:
        return False
    return unicodedata.category(ch).startswith("P")


def _is_cjk(ch: str) -> bool:
    r = ord(ch)
    return (
        (0x4E00 <= r <= 0x9FFF)
        or (0x3400 <= r <= 0x4DBF)
        or (0x20000 <= r <= 0x2A6DF)
        or (0x2A700 <= r <= 0x2B73F)
        or (0x2B740 <= r <= 0x2B81F)
        or (0x2B820 <= r <= 0x2CEAF)
        or (0xF900 <= r <= 0xFAFF)
        or (0x2F800 <= r <= 0x2FA1F)
    )


def _is_control(ch: str) -> bool:
    r = ord(ch)
    if r in (0x09, 0x0A, 0x0D):
        return False
    return r <= 0x1F or (0x7F <= r <= 0x9F) or r == 0xFFFD or r == 0x00


def _is_whitespace(ch: str) -> bool:
    r = ord(ch)
    return (
        r in (0x20, 0x09, 0x0A, 0x0D, 0xA0, 0x1680, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000)
        or (0x2000 <= r <= 0x200A)
    )


def _is_combining_mark(ch: str) -> bool:
    r = ord(ch)
    return (
        (0x0300 <= r <= 0x036F)
        or (0x1AB0 <= r <= 0x1AFF)
        or (0x1DC0 <= r <= 0x1DFF)
        or (0x20D0 <= r <= 0x20FF)
        or (0xFE20 <= r <= 0xFE2F)
    )


def encode_mne1(
    vocab: Sequence[str],
    dims: int,
    scales: Sequence[float],
    weights_int8: Sequence[int] | bytes | bytearray,
    *,
    lowercase: bool = True,
    strip_accents: bool = False,
) -> bytes:
    """Encodes vocab, float32 scales, and int8 row-major weights into MNE1."""
    vocab_size = len(vocab)
    if dims <= 0:
        raise ValueError("dims must be positive")
    if len(scales) != vocab_size:
        raise ValueError(f"scales length {len(scales)} != vocab size {vocab_size}")
    if len(weights_int8) != vocab_size * dims:
        raise ValueError(
            f"weights length {len(weights_int8)} != vocab_size * dims ({vocab_size * dims})"
        )

    encoded_tokens = [tok.encode("utf-8") for tok in vocab]
    vocab_section_bytes = sum(2 + len(b) for b in encoded_tokens)
    vocab_end = 24 + vocab_section_bytes
    scales_offset = _align4(vocab_end)
    weights_offset = scales_offset + vocab_size * 4
    total_bytes = weights_offset + vocab_size * dims

    buf = bytearray(total_bytes)
    flags = (MNE1_FLAG_LOWERCASE if lowercase else 0) | (
        MNE1_FLAG_STRIP_ACCENTS if strip_accents else 0
    )
    buf[0:4] = MNE1_MAGIC
    struct.pack_into(
        "<IIIII",
        buf,
        4,
        MNE1_VERSION,
        vocab_size,
        dims,
        flags,
        vocab_section_bytes,
    )

    offset = 24
    for tok_bytes in encoded_tokens:
        if len(tok_bytes) > 0xFFFF:
            raise ValueError(f"Token exceeds uint16 UTF-8 length: {len(tok_bytes)}")
        struct.pack_into("<H", buf, offset, len(tok_bytes))
        offset += 2
        buf[offset : offset + len(tok_bytes)] = tok_bytes
        offset += len(tok_bytes)

    struct.pack_into(f"<{vocab_size}f", buf, scales_offset, *scales)
    if isinstance(weights_int8, (bytes, bytearray)):
        buf[weights_offset:total_bytes] = weights_int8
    else:
        buf[weights_offset:total_bytes] = bytes((int(v) & 0xFF) for v in weights_int8)
    return bytes(buf)


class StaticModel:
    """Loaded MNE1 static embedding model mirroring lib/search/static_embedder.dart."""

    def __init__(
        self,
        vocab: list[str],
        dims: int,
        lowercase: bool,
        strip_accents: bool,
        scales: list[float],
        weights_raw: bytes,
    ) -> None:
        self.vocab = vocab
        self.vocab_map = {}
        for i, tok in enumerate(vocab):
            self.vocab_map.setdefault(tok, i)
        self.dims = dims
        self.lowercase = lowercase
        self.strip_accents = strip_accents
        self.scales = scales
        self.weights_raw = weights_raw
        if _np is not None and vocab_size_check(vocab, scales, weights_raw, dims):
            self._scales_np = _np.asarray(scales, dtype=_np.float32)
            self._weights_np = _np.frombuffer(weights_raw, dtype=_np.int8).reshape(
                len(vocab), dims
            )
        else:
            self._scales_np = None
            self._weights_np = None

    @classmethod
    def from_file(cls, path: Path) -> "StaticModel":
        raw = gzip.open(path, "rb").read() if path.suffix == ".gz" else path.read_bytes()
        return cls.from_bytes(raw)

    @classmethod
    def from_bytes(cls, data: bytes) -> "StaticModel":
        if len(data) < 24 or data[0:4] != MNE1_MAGIC:
            raise ValueError("Invalid MNE1 magic header")
        version, vocab_size, dims, flags, vocab_section_bytes = struct.unpack_from(
            "<IIIII", data, 4
        )
        if version != MNE1_VERSION:
            raise ValueError(f"Unsupported MNE1 version: {version}")
        vocab_end = 24 + vocab_section_bytes
        offset = 24
        vocab: list[str] = []
        for _ in range(vocab_size):
            (length,) = struct.unpack_from("<H", data, offset)
            offset += 2
            vocab.append(data[offset : offset + length].decode("utf-8"))
            offset += length
        scales_offset = _align4(vocab_end)
        weights_offset = scales_offset + vocab_size * 4
        scales = list(struct.unpack_from(f"<{vocab_size}f", data, scales_offset))
        weights_raw = data[weights_offset : weights_offset + vocab_size * dims]
        return cls(
            vocab=vocab,
            dims=dims,
            lowercase=bool(flags & MNE1_FLAG_LOWERCASE),
            strip_accents=bool(flags & MNE1_FLAG_STRIP_ACCENTS),
            scales=scales,
            weights_raw=weights_raw,
        )

    def tokenize(self, text: str, max_input_chars_per_word: int = 100) -> list[int]:
        if not text:
            return []
        normalized = text.lower() if self.lowercase else text
        if self.strip_accents:
            decomposed = unicodedata.normalize("NFD", normalized)
            normalized = "".join(ch for ch in decomposed if not _is_combining_mark(ch))

        pre_tokens: list[str] = []
        buf: list[str] = []
        for ch in normalized:
            if _is_whitespace(ch) or _is_control(ch):
                if buf:
                    pre_tokens.append("".join(buf))
                    buf.clear()
            elif _is_punctuation(ch) or _is_cjk(ch):
                if buf:
                    pre_tokens.append("".join(buf))
                    buf.clear()
                pre_tokens.append(ch)
            else:
                buf.append(ch)
        if buf:
            pre_tokens.append("".join(buf))

        ids: list[int] = []
        for word in pre_tokens:
            if not word or len(word) > max_input_chars_per_word:
                continue
            direct = self.vocab_map.get(word)
            if direct is not None:
                ids.append(direct)
                continue
            sub_ids: list[int] = []
            start = 0
            length = len(word)
            ok = True
            while start < length:
                end = length
                found = None
                while start < end:
                    piece = word[start:end] if start == 0 else "##" + word[start:end]
                    tid = self.vocab_map.get(piece)
                    if tid is not None:
                        found = tid
                        break
                    end -= 1
                if found is None:
                    ok = False
                    break
                sub_ids.append(found)
                start = end
            if ok:
                ids.extend(sub_ids)
        return ids

    def embed(self, text: str) -> list[float] | None:
        ids = self.tokenize(text)
        if not ids:
            return None
        if self._weights_np is not None and self._scales_np is not None:
            valid = [tid for tid in ids if 0 <= tid < len(self.vocab)]
            if not valid:
                return None
            idx = _np.asarray(valid, dtype=_np.int64)
            vecs = (
                self._weights_np[idx].astype(_np.float32)
                * self._scales_np[idx, None]
            )
            mean_vec = vecs.mean(axis=0)
            sum_sq = float(_np.dot(mean_vec, mean_vec))
            if sum_sq <= 0.0 or not math.isfinite(sum_sq):
                return None
            return (mean_vec / math.sqrt(sum_sq)).tolist()
        dims = self.dims
        acc = [0.0] * dims
        used = 0
        for tid in ids:
            if 0 <= tid < len(self.vocab):
                scale = self.scales[tid]
                base = tid * dims
                row = self.weights_raw[base : base + dims]
                for d in range(dims):
                    signed = row[d] - 256 if row[d] >= 128 else row[d]
                    acc[d] += signed * scale
                used += 1
        if used == 0:
            return None
        inv_used = 1.0 / used
        sum_sq = 0.0
        for d in range(dims):
            v = acc[d] * inv_used
            acc[d] = v
            sum_sq += v * v
        if sum_sq <= 0.0 or not math.isfinite(sum_sq):
            return None
        inv_norm = 1.0 / math.sqrt(sum_sq)
        return [v * inv_norm for v in acc]


def vocab_size_check(
    vocab: Sequence[str],
    scales: Sequence[float],
    weights_raw: bytes,
    dims: int,
) -> bool:
    return len(scales) == len(vocab) and len(weights_raw) == len(vocab) * dims


def encode_mnv1(
    entries: Sequence[tuple[str, Sequence[float]]],
    dims: int,
    *,
    include_int8_rescore: bool = True,
) -> bytes:
    """Encodes `(poem_key, vector)` entries into the MNV1 binary format."""
    if dims <= 0 or dims % 32 != 0:
        raise ValueError(f"dims must be a positive multiple of 32, got {dims}")
    count = len(entries)
    words_per_vec = dims // 32

    key_to_idx: dict[str, int] = {}
    unique_keys: list[bytes] = []
    keys_section_bytes = 0
    key_indices: list[int] = []

    for poem_key, vec in entries:
        if len(vec) != dims:
            raise ValueError(f"vector length {len(vec)} != dims {dims}")
        idx = key_to_idx.get(poem_key)
        if idx is None:
            encoded = poem_key.encode("utf-8")
            if len(encoded) > 0xFFFF:
                raise ValueError(f"poem_key too long: {poem_key}")
            idx = len(unique_keys)
            key_to_idx[poem_key] = idx
            unique_keys.append(encoded)
            keys_section_bytes += 2 + len(encoded)
        key_indices.append(idx)

    keys_end = 32 + keys_section_bytes
    indices_offset = _align4(keys_end)
    codes_offset = indices_offset + count * 4
    scales_offset = codes_offset + count * words_per_vec * 4
    int8_offset = scales_offset + count * 4
    total_bytes = int8_offset + count * dims if include_int8_rescore else scales_offset

    buf = bytearray(total_bytes)
    buf[0:4] = MNV1_MAGIC
    flags = MNV1_FLAG_HAS_INT8 if include_int8_rescore else 0
    struct.pack_into(
        "<IIIIIII",
        buf,
        4,
        MNV1_VERSION,
        count,
        dims,
        flags,
        len(unique_keys),
        keys_section_bytes,
        0,
    )

    offset = 32
    for key_bytes in unique_keys:
        struct.pack_into("<H", buf, offset, len(key_bytes))
        offset += 2
        buf[offset : offset + len(key_bytes)] = key_bytes
        offset += len(key_bytes)

    if count:
        struct.pack_into(f"<{count}I", buf, indices_offset, *key_indices)

    if count and _np is not None:
        mat = _np.asarray([v for _, v in entries], dtype=_np.float32)
        norms = _np.linalg.norm(mat, axis=1, keepdims=True)
        normalized = _np.where(norms > 0.0, mat / _np.where(norms > 0.0, norms, 1.0), 0.0)

        bits = (normalized >= 0.0).reshape(count, words_per_vec, 32).astype(_np.uint32)
        bit_weights = (_np.uint32(1) << _np.arange(32, dtype=_np.uint32))
        codes = _np.sum(bits * bit_weights, axis=2, dtype=_np.uint32).astype("<u4")
        buf[codes_offset:scales_offset] = codes.tobytes()

        if include_int8_rescore:
            max_abs = _np.max(_np.abs(normalized), axis=1)
            scales = _np.where(max_abs > 0.0, max_abs / _np.float32(127.0), _np.float32(0.0)).astype("<f4")
            buf[scales_offset:int8_offset] = scales.tobytes()
            safe_scales = _np.where(scales > 0.0, scales, _np.float32(1.0))[:, None]
            scaled = _np.where(scales[:, None] > 0.0, normalized / safe_scales, 0.0)
            q = _np.clip(_np.rint(scaled), -127, 127).astype(_np.int8)
            buf[int8_offset:total_bytes] = q.tobytes()
        return bytes(buf)

    for i, (_, raw_vec) in enumerate(entries):
        sum_sq = sum(v * v for v in raw_vec)
        inv_norm = 1.0 / math.sqrt(sum_sq) if sum_sq > 0.0 else 0.0
        normalized = [v * inv_norm for v in raw_vec]
        max_abs = max((abs(v) for v in normalized), default=0.0)

        code_base = codes_offset + i * words_per_vec * 4
        for w in range(words_per_vec):
            word = 0
            base = w * 32
            for b in range(32):
                if normalized[base + b] >= 0.0:
                    word |= 1 << b
            struct.pack_into("<I", buf, code_base + w * 4, word)

        if include_int8_rescore:
            scale = max_abs / 127.0 if max_abs > 0.0 else 0.0
            struct.pack_into("<f", buf, scales_offset + i * 4, scale)
            inv_scale = 1.0 / scale if scale > 0.0 else 0.0
            vec_base = int8_offset + i * dims
            for d in range(dims):
                q = int(round(normalized[d] * inv_scale))
                q = max(-127, min(127, q))
                buf[vec_base + d] = q & 0xFF

    return bytes(buf)


def chunk_words(text: str, max_words: int = 220, window: int = 180, stride: int = 120) -> list[str]:
    words = text.split()
    if len(words) <= max_words:
        return [text]
    chunks: list[str] = []
    start = 0
    while start < len(words):
        end = min(start + window, len(words))
        chunks.append(" ".join(words[start:end]))
        if end == len(words):
            break
        start += stride
    return chunks


def _hf_cache_dir(model_id: str) -> Path:
    xdg = os.environ.get("XDG_CACHE_HOME")
    base = Path(xdg) if xdg else Path.home() / ".cache"
    safe = model_id.replace("/", "__")
    cache_dir = base / "mneme-vectors" / safe
    cache_dir.mkdir(parents=True, exist_ok=True)
    return cache_dir


def _download_hf_file(model_id: str, filename: str, cache_dir: Path) -> Path:
    dest = cache_dir / filename
    if dest.exists() and dest.stat().st_size > 0:
        return dest
    url = f"https://huggingface.co/{model_id}/resolve/main/{filename}"
    tmp = dest.with_suffix(dest.suffix + ".part")
    req = urllib.request.Request(url, headers={"User-Agent": "mneme-build-vectors/1.0"})
    print(f"  ↳ Downloading {url}...")
    with urllib.request.urlopen(req, timeout=300) as resp, tmp.open("wb") as out:
        while chunk := resp.read(1 << 20):
            out.write(chunk)
    tmp.replace(dest)
    return dest


def _read_safetensors_embedding(path: Path) -> tuple[list[int], bytes, str]:
    """Reads `embedding.weight` metadata and raw bytes from a safetensors file."""
    with path.open("rb") as f:
        header_len_raw = f.read(8)
        if len(header_len_raw) != 8:
            raise ValueError(f"Invalid safetensors file: {path}")
        (header_len,) = struct.unpack("<Q", header_len_raw)
        header = json.loads(f.read(header_len).decode("utf-8"))
        tensor_meta = header.get("embedding.weight")
        if not isinstance(tensor_meta, dict):
            raise ValueError(f"No embedding.weight tensor found in {path}")
        dtype = str(tensor_meta["dtype"])
        shape = [int(x) for x in tensor_meta["shape"]]
        start, end = (int(x) for x in tensor_meta["data_offsets"])
        data_start = 8 + header_len
        f.seek(data_start + start)
        raw = f.read(end - start)
    if len(raw) != (end - start):
        raise ValueError(f"Truncated safetensors payload in {path}")
    return shape, raw, dtype


def export_model_from_hf(
    model_id: str,
    model_out: Path,
    *,
    dims: int = 256,
    vocab_limit: int = 135_000,
) -> dict[str, object]:
    """Exports a HuggingFace static embedding model to gzipped MNE1 format."""
    cache_dir = _hf_cache_dir(model_id)
    tokenizer_path = _download_hf_file(model_id, "tokenizer.json", cache_dir)
    weights_path = _download_hf_file(model_id, "model.safetensors", cache_dir)

    tokenizer_data = json.loads(tokenizer_path.read_text(encoding="utf-8"))
    vocab_dict: dict[str, int] = tokenizer_data["model"]["vocab"]
    ordered_tokens = [tok for tok, _ in sorted(vocab_dict.items(), key=lambda kv: kv[1])]

    normalizer = tokenizer_data.get("normalizer") or {}
    lowercase = bool(normalizer.get("lowercase", True))
    strip_accents = bool(normalizer.get("strip_accents", False))
    print(
        f"  ↳ Tokenizer vocab={len(ordered_tokens)}, "
        f"lowercase={lowercase}, strip_accents={strip_accents}"
    )

    shape, raw_weights, dtype = _read_safetensors_embedding(weights_path)
    if len(shape) != 2:
        raise ValueError(f"Expected 2D embedding matrix, got shape {shape}")
    vocab_rows, full_dims = shape
    if vocab_rows < len(ordered_tokens):
        ordered_tokens = ordered_tokens[:vocab_rows]
    use_dims = min(dims, full_dims)

    selected_indices: list[int] | None = None
    if vocab_limit > 0 and len(ordered_tokens) > vocab_limit:
        selected_indices = []
        # Keep special tokens and priority Latin/Cyrillic vocabulary first.
        for idx, tok in enumerate(ordered_tokens):
            if idx < 1024 or _is_target_script_token(tok):
                selected_indices.append(idx)
            if len(selected_indices) >= vocab_limit:
                break
        if len(selected_indices) < vocab_limit:
            chosen = set(selected_indices)
            for idx in range(len(ordered_tokens)):
                if idx not in chosen:
                    selected_indices.append(idx)
                    if len(selected_indices) >= vocab_limit:
                        break
        selected_indices.sort()
        ordered_tokens = [ordered_tokens[i] for i in selected_indices]

    if _np is not None:
        if dtype == "F16":
            full_mat = _np.frombuffer(raw_weights, dtype="<f2").reshape(vocab_rows, full_dims)
        elif dtype == "F32":
            full_mat = _np.frombuffer(raw_weights, dtype="<f4").reshape(vocab_rows, full_dims)
        else:
            raise ValueError(f"Unsupported embedding dtype: {dtype}")
        matrix = full_mat[:, :use_dims].astype(_np.float32)
        if selected_indices is not None:
            matrix = matrix[_np.asarray(selected_indices, dtype=_np.int64)]
        max_abs = _np.max(_np.abs(matrix), axis=1)
        scales_np = _np.where(
            max_abs > 0.0, max_abs / _np.float32(127.0), _np.float32(0.0)
        ).astype(_np.float32)
        safe_scales = _np.where(scales_np > 0.0, scales_np, _np.float32(1.0))[:, None]
        scaled = _np.where(scales_np[:, None] > 0.0, matrix / safe_scales, 0.0)
        q_bytes = _np.clip(_np.rint(scaled), -127, 127).astype(_np.int8).tobytes()
        scales = scales_np.tolist()
    else:
        if dtype == "F16":
            fmt, item_size = "<e", 2
        elif dtype == "F32":
            fmt, item_size = "<f", 4
        else:
            raise ValueError(f"Unsupported embedding dtype: {dtype}")
        indices = (
            selected_indices
            if selected_indices is not None
            else list(range(len(ordered_tokens)))
        )
        row_stride = full_dims * item_size
        scales = []
        q_bytes = bytearray(len(indices) * use_dims)
        for out_row, src_row in enumerate(indices):
            base = src_row * row_stride
            vals = struct.unpack_from(f"<{use_dims}{fmt[1]}", raw_weights, base)
            max_abs = max((abs(v) for v in vals), default=0.0)
            scale = max_abs / 127.0 if max_abs > 0.0 else 0.0
            scales.append(scale)
            if scale > 0.0:
                inv = 1.0 / scale
                q_base = out_row * use_dims
                for d in range(use_dims):
                    q = max(-127, min(127, int(round(vals[d] * inv))))
                    q_bytes[q_base + d] = q & 0xFF

    payload = encode_mne1(
        ordered_tokens,
        use_dims,
        scales,
        q_bytes,
        lowercase=lowercase,
        strip_accents=strip_accents,
    )
    model_out.parent.mkdir(parents=True, exist_ok=True)
    with gzip.open(model_out, "wb", compresslevel=6) as f:
        f.write(payload)

    return {
        "id": model_out.name,
        "file": model_out.name,
        "size": model_out.stat().st_size,
        "sha256": _sha256_file(model_out),
        "dims": use_dims,
        "vocab_size": len(ordered_tokens),
        "version": "1.0",
        "license": "MIT",
        "source_model": model_id,
    }


def _open_db(db_path: Path) -> tuple[sqlite3.Connection, Path | None]:
    if db_path.suffix == ".gz":
        tmp = tempfile.NamedTemporaryFile(suffix=".db", delete=False)
        try:
            with gzip.open(db_path, "rb") as src:
                while chunk := src.read(1 << 20):
                    tmp.write(chunk)
        finally:
            tmp.close()
        return sqlite3.connect(tmp.name), Path(tmp.name)
    return sqlite3.connect(str(db_path)), None


def build_vector_index(
    model: StaticModel,
    db_path: Path,
    vec_out: Path,
    *,
    model_id: str = DEFAULT_MODEL_FILENAME,
    include_int8_rescore: bool = True,
) -> dict[str, object]:
    conn, tmp_path = _open_db(db_path)
    try:
        rows = conn.execute(
            "SELECT poem_key, title, author_names, body FROM poems ORDER BY id"
        ).fetchall()
    finally:
        conn.close()
        if tmp_path is not None and tmp_path.exists():
            tmp_path.unlink()

    entries: list[tuple[str, list[float]]] = []
    for poem_key, title, author_names, body in rows:
        header = f"{title} — {author_names}".strip()
        for chunk in chunk_words(body or ""):
            text = f"{header}\n{chunk}" if chunk else header
            vec = model.embed(text)
            if vec is not None:
                entries.append((poem_key, vec))

    payload = encode_mnv1(
        entries,
        model.dims,
        include_int8_rescore=include_int8_rescore,
    )
    vec_out.parent.mkdir(parents=True, exist_ok=True)
    with gzip.open(vec_out, "wb", compresslevel=6) as f:
        f.write(payload)

    return {
        "file": vec_out.name,
        "size": vec_out.stat().st_size,
        "sha256": _sha256_file(vec_out),
        "model_id": model_id,
        "dims": model.dims,
        "count": len(entries),
        "has_int8_rescore": include_int8_rescore,
    }


def _update_manifest(
    manifest_path: Path,
    model_info: dict[str, object] | None,
    vector_infos: dict[str, dict[str, object]],
) -> None:
    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    if model_info is not None:
        manifest["embedding_model"] = model_info
    for lang, vinfo in vector_infos.items():
        entry = manifest.get(lang)
        if not isinstance(entry, dict):
            continue
        entry["schema_version"] = 3
        modules = entry.setdefault("modules", {})
        if isinstance(modules, dict):
            modules["vectors"] = vinfo
    manifest_path.write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")


def main(argv: Sequence[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Export MNE1 static embedding models and build MNV1 vector indexes."
    )
    parser.add_argument("--export-model", action="store_true")
    parser.add_argument("--model-id", default=DEFAULT_MODEL_ID)
    parser.add_argument("--dims", type=int, default=256)
    parser.add_argument("--vocab-limit", type=int, default=135_000)
    parser.add_argument(
        "--model-out",
        default=os.path.join("assets", "database", DEFAULT_MODEL_FILENAME),
    )
    parser.add_argument(
        "--model-file",
        default=None,
        help="Path to an existing MNE1 (.bin or .bin.gz) model file.",
    )
    parser.add_argument("--db", default=None, help="Single SQLite DB (.db or .db.gz).")
    parser.add_argument("--vec-out", default=None, help="Output MNV1 path for --db.")
    parser.add_argument("--db-dir", default="assets/database")
    parser.add_argument(
        "--languages",
        default="",
        help="Comma-separated language codes to index from --db-dir.",
    )
    parser.add_argument("--no-int8-rescore", action="store_true")
    parser.add_argument("--update-manifest", default=None)
    args = parser.parse_args(argv)

    model_info: dict[str, object] | None = None
    model_path = Path(args.model_file or args.model_out)

    if args.export_model:
        print(
            f"Exporting {args.model_id} -> {model_path} "
            f"({args.dims}d, vocab<={args.vocab_limit})..."
        )
        model_info = export_model_from_hf(
            args.model_id,
            model_path,
            dims=args.dims,
            vocab_limit=args.vocab_limit,
        )
        print(f"  ✓ Exported {model_info['size']} bytes (sha256={model_info['sha256']})")

    vector_infos: dict[str, dict[str, object]] = {}
    if args.db and args.vec_out:
        model = StaticModel.from_file(model_path)
        db_path = Path(args.db)
        vec_out = Path(args.vec_out)
        print(f"Indexing {db_path} -> {vec_out}...")
        info = build_vector_index(
            model,
            db_path,
            vec_out,
            model_id=model_path.name,
            include_int8_rescore=not args.no_int8_rescore,
        )
        lang = db_path.name.replace(".db.gz", "").replace(".db", "")
        vector_infos[lang] = info
        print(f"  ✓ Indexed {info['count']} vectors ({info['size']} bytes)")
    elif args.languages:
        model = StaticModel.from_file(model_path)
        db_dir = Path(args.db_dir)
        for lang in [item.strip() for item in args.languages.split(",") if item.strip()]:
            db_path = db_dir / f"{lang}.db"
            if not db_path.exists():
                gz_path = db_dir / f"{lang}.db.gz"
                if not gz_path.exists():
                    print(
                        f"  ! Skipping {lang}: neither {db_path} nor {gz_path} found",
                        file=sys.stderr,
                    )
                    continue
                db_path = gz_path
            vec_out = db_dir / f"{lang}.vec.bin.gz"
            print(f"Indexing {lang} ({db_path}) -> {vec_out}...")
            info = build_vector_index(
                model,
                db_path,
                vec_out,
                model_id=model_path.name,
                include_int8_rescore=not args.no_int8_rescore,
            )
            vector_infos[lang] = info
            print(f"  ✓ Indexed {info['count']} vectors ({info['size']} bytes)")

    if args.update_manifest:
        manifest_path = Path(args.update_manifest)
        if manifest_path.exists():
            _update_manifest(manifest_path, model_info, vector_infos)
            print(f"  ✓ Updated {manifest_path}")
        else:
            print(f"  ! Manifest not found: {manifest_path}", file=sys.stderr)

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
