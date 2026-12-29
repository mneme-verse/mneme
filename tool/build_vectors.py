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
import subprocess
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

MNB1_MAGIC = b"MNB1"
MNB1_VERSION = 1
MNB1_FLAG_LOWERCASE = 1
MNB1_FLAG_STRIP_ACCENTS = 2
MNB1_FLAG_CLS_POOLING = 4

DEFAULT_MODEL_ID = "hotchpotch/bekko-static-embedding-v1"
DEFAULT_MODEL_FILENAME = "emb-bekko-multi-256d-int8.bin.gz"

DEFAULT_BERT_MODEL_ID = "sergeyzh/rubert-mini-frida"
DEFAULT_BERT_MODEL_FILENAME = "emb-rubert-mini-frida-312d-int8.bin.gz"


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
    if db_path.suffix == ".zst":
        tmp = tempfile.NamedTemporaryFile(suffix=".db", delete=False)
        try:
            try:
                import zstandard

                dctx = zstandard.ZstdDecompressor()
                with db_path.open("rb") as src:
                    dctx.copy_stream(src, tmp)
            except ImportError:
                tmp.close()
                subprocess.run(
                    ["zstd", "-dc", "-f", str(db_path), "-o", tmp.name],
                    check=True,
                )
        finally:
            if not tmp.closed:
                tmp.close()
        return sqlite3.connect(tmp.name), Path(tmp.name)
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
        entry["schema_version"] = max(int(entry.get("schema_version") or 3), 3)
        modules = entry.setdefault("modules", {})
        if isinstance(modules, dict):
            modules["vectors"] = vinfo
    manifest_path.write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")


def _quantize_matrix_int8(arr: "_np.ndarray") -> tuple["_np.ndarray", "_np.ndarray"]:
    """Per-row symmetric int8 quantization returning (scales_f32, weights_i8)."""
    arr_f32 = _np.asarray(arr, dtype=_np.float32)
    max_abs = _np.max(_np.abs(arr_f32), axis=1)
    scales = _np.where(max_abs > 0.0, max_abs / 127.0, 0.0).astype("<f4")
    inv = _np.where(scales > 0.0, 1.0 / _np.maximum(scales, 1e-30), 0.0)
    q = _np.clip(_np.rint(arr_f32 * inv[:, None]), -127, 127).astype(_np.int8)
    return scales, q


def encode_mnb1(
    vocab: Sequence[str],
    hidden_size: int,
    output_dims: int,
    intermediate_size: int,
    num_heads: int,
    max_positions: int,
    cls_token_id: int,
    sep_token_id: int,
    unk_token_id: int,
    word_scales: Sequence[float] | "_np.ndarray",
    word_weights_i8: bytes | bytearray | "_np.ndarray",
    pos_embeddings: Sequence[float] | "_np.ndarray",
    emb_ln_weight: Sequence[float] | "_np.ndarray",
    emb_ln_bias: Sequence[float] | "_np.ndarray",
    layers: Sequence[dict[str, object]],
    *,
    query_prefix: str = "",
    lowercase: bool = False,
    strip_accents: bool = False,
    cls_pooling: bool = False,
) -> bytes:
    """Encodes quantized BERT weights into MNB1 matching lib/search/bert_embedder.dart."""
    vocab_size = len(vocab)
    if (
        vocab_size == 0
        or hidden_size <= 0
        or hidden_size % 4 != 0
        or output_dims < hidden_size
        or intermediate_size <= 0
        or intermediate_size % 4 != 0
        or len(layers) == 0
        or num_heads <= 0
        or hidden_size % num_heads != 0
        or max_positions < 4
    ):
        raise ValueError("Invalid MNB1 model configuration")

    encoded_tokens = [tok.encode("utf-8") for tok in vocab]
    vocab_section_bytes = sum(2 + len(b) for b in encoded_tokens)
    prefix_bytes = query_prefix.encode("utf-8")
    weights_start = _align4(64 + vocab_section_bytes + len(prefix_bytes))
    flags = (
        (MNB1_FLAG_LOWERCASE if lowercase else 0)
        | (MNB1_FLAG_STRIP_ACCENTS if strip_accents else 0)
        | (MNB1_FLAG_CLS_POOLING if cls_pooling else 0)
    )

    out = bytearray()
    out.extend(MNB1_MAGIC)
    out.extend(
        struct.pack(
            "<15I",
            MNB1_VERSION,
            vocab_size,
            hidden_size,
            output_dims,
            intermediate_size,
            len(layers),
            num_heads,
            max_positions,
            flags,
            cls_token_id,
            sep_token_id,
            unk_token_id,
            vocab_section_bytes,
            len(prefix_bytes),
            0,
        )
    )
    for tok_b in encoded_tokens:
        out.extend(struct.pack("<H", len(tok_b)))
        out.extend(tok_b)
    out.extend(prefix_bytes)
    if len(out) < weights_start:
        out.extend(b"\x00" * (weights_start - len(out)))

    def _put_f32(vals: object) -> None:
        if _np is not None:
            out.extend(_np.asarray(vals, dtype="<f4").tobytes())
        else:
            seq = list(vals)  # type: ignore[arg-type]
            out.extend(struct.pack(f"<{len(seq)}f", *seq))

    def _put_i8(vals: object) -> None:
        if isinstance(vals, (bytes, bytearray)):
            out.extend(vals)
        elif _np is not None:
            out.extend(_np.asarray(vals, dtype=_np.int8).tobytes())
        else:
            seq = list(vals)  # type: ignore[arg-type]
            out.extend(bytes(v & 0xFF for v in seq))

    def _put_linear(lin: dict[str, object]) -> None:
        _put_f32(lin["scales"])
        _put_i8(lin["weights"])
        _put_f32(lin["bias"])

    _put_f32(word_scales)
    _put_i8(word_weights_i8)
    _put_f32(pos_embeddings)
    _put_f32(emb_ln_weight)
    _put_f32(emb_ln_bias)
    for layer in layers:
        for key in ("q", "k", "v", "o"):
            _put_linear(layer[key])  # type: ignore[arg-type]
        _put_f32(layer["attn_ln_w"])
        _put_f32(layer["attn_ln_b"])
        _put_linear(layer["ffn_up"])  # type: ignore[arg-type]
        _put_linear(layer["ffn_down"])  # type: ignore[arg-type]
        _put_f32(layer["ffn_ln_w"])
        _put_f32(layer["ffn_ln_b"])

    return bytes(out)


def export_bert_model_from_hf(
    model_id: str,
    model_out: Path,
    *,
    output_dims: int = 320,
    max_positions: int = 128,
    query_prefix: str = "search_query: ",
) -> dict[str, object]:
    """Exports a HuggingFace BertModel into quantized MNB1 (.bin.gz)."""
    import numpy as np  # type: ignore[import-not-found]
    import torch  # type: ignore[import-not-found]
    from huggingface_hub import hf_hub_download  # type: ignore[import-not-found]
    from transformers import AutoConfig, AutoModel, AutoTokenizer  # type: ignore[import-not-found]

    global _np
    _np = np

    cfg = AutoConfig.from_pretrained(model_id)
    tokenizer = AutoTokenizer.from_pretrained(model_id)
    model = AutoModel.from_pretrained(model_id, config=cfg).eval()

    vocab_map = tokenizer.get_vocab()
    vocab_size = int(cfg.vocab_size)
    ordered_vocab = [""] * vocab_size
    for tok, idx in vocab_map.items():
        if 0 <= idx < vocab_size:
            ordered_vocab[idx] = tok

    cls_id = int(tokenizer.cls_token_id)
    sep_id = int(tokenizer.sep_token_id)
    unk_id = int(tokenizer.unk_token_id)
    lowercase = bool(getattr(tokenizer, "do_lower_case", False))
    strip_accents = bool(getattr(tokenizer, "strip_accents", False) or False)

    cls_pooling = False
    try:
        pool_path = hf_hub_download(model_id, "1_Pooling/config.json")
        pool_cfg = json.loads(Path(pool_path).read_text(encoding="utf-8"))
        cls_pooling = bool(pool_cfg.get("pooling_mode_cls_token", False)) and not bool(
            pool_cfg.get("pooling_mode_mean_tokens", True)
        )
    except Exception:
        pass

    hidden_size = int(cfg.hidden_size)
    intermediate_size = int(cfg.intermediate_size)
    num_heads = int(cfg.num_attention_heads)
    if hidden_size % 4 != 0 or intermediate_size % 4 != 0:
        raise ValueError("hidden_size and intermediate_size must be multiples of 4")
    if output_dims < hidden_size or output_dims % 32 != 0:
        raise ValueError("output_dims must be >= hidden_size and a multiple of 32")

    with torch.no_grad():
        emb = model.embeddings
        word_emb = emb.word_embeddings.weight.detach().cpu().float().numpy()
        word_scales, word_q = _quantize_matrix_int8(word_emb)

        pos_emb = emb.position_embeddings.weight.detach().cpu().float().numpy()[:max_positions].copy()
        if hasattr(emb, "token_type_embeddings") and emb.token_type_embeddings is not None:
            tt0 = emb.token_type_embeddings.weight[0].detach().cpu().float().numpy()
            pos_emb = pos_emb + tt0[None, :]
        emb_ln_w = emb.LayerNorm.weight.detach().cpu().float().numpy()
        emb_ln_b = emb.LayerNorm.bias.detach().cpu().float().numpy()

        def _lin(module: object) -> dict[str, object]:
            w = module.weight.detach().cpu().float().numpy()  # type: ignore[attr-defined]
            b = module.bias.detach().cpu().float().numpy()  # type: ignore[attr-defined]
            s, q = _quantize_matrix_int8(w)
            return {"scales": s, "weights": q, "bias": b}

        layers: list[dict[str, object]] = []
        for layer in model.encoder.layer:
            layers.append(
                {
                    "q": _lin(layer.attention.self.query),
                    "k": _lin(layer.attention.self.key),
                    "v": _lin(layer.attention.self.value),
                    "o": _lin(layer.attention.output.dense),
                    "attn_ln_w": layer.attention.output.LayerNorm.weight.detach().cpu().float().numpy(),
                    "attn_ln_b": layer.attention.output.LayerNorm.bias.detach().cpu().float().numpy(),
                    "ffn_up": _lin(layer.intermediate.dense),
                    "ffn_down": _lin(layer.output.dense),
                    "ffn_ln_w": layer.output.LayerNorm.weight.detach().cpu().float().numpy(),
                    "ffn_ln_b": layer.output.LayerNorm.bias.detach().cpu().float().numpy(),
                }
            )

    payload = encode_mnb1(
        ordered_vocab,
        hidden_size=hidden_size,
        output_dims=output_dims,
        intermediate_size=intermediate_size,
        num_heads=num_heads,
        max_positions=max_positions,
        cls_token_id=cls_id,
        sep_token_id=sep_id,
        unk_token_id=unk_id,
        word_scales=word_scales,
        word_weights_i8=word_q,
        pos_embeddings=pos_emb,
        emb_ln_weight=emb_ln_w,
        emb_ln_bias=emb_ln_b,
        layers=layers,
        query_prefix=query_prefix,
        lowercase=lowercase,
        strip_accents=strip_accents,
        cls_pooling=cls_pooling,
    )
    model_out.parent.mkdir(parents=True, exist_ok=True)
    with gzip.open(model_out, "wb", compresslevel=6) as f:
        f.write(payload)

    return {
        "id": model_out.name,
        "file": model_out.name,
        "size": model_out.stat().st_size,
        "sha256": _sha256_file(model_out),
        "dims": output_dims,
        "hidden_size": hidden_size,
        "vocab_size": vocab_size,
        "version": "2.0",
        "license": "MIT",
        "source_model": model_id,
    }


def encode_mnv1_numpy(
    poem_keys: Sequence[str],
    vectors: "_np.ndarray",
    *,
    include_int8_rescore: bool = True,
) -> bytes:
    """Fast vectorized MNV1 encoder matching lib/search/vector_index.dart."""
    import numpy as np  # type: ignore[import-not-found]

    vecs = np.asarray(vectors, dtype=np.float32)
    count, dims = vecs.shape
    if count != len(poem_keys):
        raise ValueError(f"poem_keys len {len(poem_keys)} != vectors rows {count}")
    if dims <= 0 or dims % 32 != 0:
        raise ValueError(f"dims must be a positive multiple of 32: {dims}")

    key_to_idx: dict[str, int] = {}
    unique_keys_bytes: list[bytes] = []
    key_indices = np.empty(count, dtype="<u4")
    for i, key in enumerate(poem_keys):
        idx = key_to_idx.get(key)
        if idx is None:
            kb = key.encode("utf-8")
            idx = len(unique_keys_bytes)
            key_to_idx[key] = idx
            unique_keys_bytes.append(kb)
        key_indices[i] = idx

    keys_section_bytes = sum(2 + len(b) for b in unique_keys_bytes)
    keys_end = 32 + keys_section_bytes
    pad = _align4(keys_end) - keys_end

    norms = np.linalg.norm(vecs, axis=1, keepdims=True)
    inv_norms = np.where(norms > 0.0, 1.0 / np.maximum(norms, 1e-30), 0.0)
    normed = vecs * inv_norms

    # Pack sign bits (vec >= 0.0) LSB-first per 32-bit little-endian word.
    bits = (normed >= 0.0).astype(np.uint8)
    packed = np.packbits(bits.reshape(count, dims // 8, 8), axis=2, bitorder="little")
    codes = packed.reshape(count, dims // 32, 4).view("<u4").reshape(count, dims // 32)

    flags = MNV1_FLAG_HAS_INT8 if include_int8_rescore else 0
    out = bytearray()
    out.extend(MNV1_MAGIC)
    out.extend(
        struct.pack(
            "<7I",
            MNV1_VERSION,
            count,
            dims,
            flags,
            len(unique_keys_bytes),
            keys_section_bytes,
            0,
        )
    )
    for kb in unique_keys_bytes:
        out.extend(struct.pack("<H", len(kb)))
        out.extend(kb)
    if pad:
        out.extend(b"\x00" * pad)
    out.extend(key_indices.tobytes())
    out.extend(codes.tobytes())

    if include_int8_rescore:
        scales, q = _quantize_matrix_int8(normed)
        out.extend(scales.tobytes())
        out.extend(q.tobytes())
    return bytes(out)


def decode_mnv1(data: bytes) -> tuple[list[str], int, bool, list[tuple[bytes, bytes, bytes]]]:
    """Decodes an MNV1 payload into (poem_keys, dims, has_int8, rows).

    Each row is `(code_bytes, scale_bytes, q_bytes)`, with empty `scale_bytes`
    and `q_bytes` when `has_int8` is False.
    """
    if len(data) < 32 or data[0:4] != MNV1_MAGIC:
        raise ValueError("Invalid MNV1 magic header")
    (
        version,
        count,
        dims,
        flags,
        unique_keys_count,
        keys_section_bytes,
        _reserved,
    ) = struct.unpack_from("<7I", data, 4)
    if version != MNV1_VERSION:
        raise ValueError(f"Unsupported MNV1 version: {version}")
    if dims <= 0 or dims % 32 != 0:
        raise ValueError(f"Invalid MNV1 dims: {dims}")

    offset = 32
    keys_end = 32 + keys_section_bytes
    if keys_end > len(data):
        raise ValueError("Truncated MNV1 key section")
    unique_keys: list[str] = []
    for _ in range(unique_keys_count):
        if offset + 2 > keys_end:
            raise ValueError("Truncated MNV1 key length")
        (klen,) = struct.unpack_from("<H", data, offset)
        offset += 2
        if offset + klen > keys_end:
            raise ValueError("Truncated MNV1 key bytes")
        unique_keys.append(data[offset : offset + klen].decode("utf-8"))
        offset += klen

    idx_offset = _align4(keys_end)
    idx_end = idx_offset + count * 4
    code_row_bytes = dims // 8
    codes_end = idx_end + count * code_row_bytes
    if codes_end > len(data):
        raise ValueError("Truncated MNV1 indices or sign codes")

    key_indices = struct.unpack_from(f"<{count}I", data, idx_offset) if count else ()
    poem_keys = [unique_keys[ki] for ki in key_indices]

    has_int8 = bool(flags & MNV1_FLAG_HAS_INT8)
    scales_offset = codes_end
    q_offset = scales_offset + count * 4
    if has_int8 and q_offset + count * dims > len(data):
        raise ValueError("Truncated MNV1 int8 rescore section")

    rows: list[tuple[bytes, bytes, bytes]] = []
    for i in range(count):
        c_start = idx_end + i * code_row_bytes
        code_bytes = bytes(data[c_start : c_start + code_row_bytes])
        if has_int8:
            s_start = scales_offset + i * 4
            q_start = q_offset + i * dims
            scale_bytes = bytes(data[s_start : s_start + 4])
            q_bytes = bytes(data[q_start : q_start + dims])
        else:
            scale_bytes = b""
            q_bytes = b""
        rows.append((code_bytes, scale_bytes, q_bytes))
    return poem_keys, dims, has_int8, rows


def encode_mnv1_raw(
    poem_keys: Sequence[str],
    dims: int,
    rows: Sequence[tuple[bytes, bytes, bytes]],
    *,
    include_int8_rescore: bool = True,
) -> bytes:
    """Assembles an MNV1 payload from pre-encoded per-row byte tuples."""
    count = len(poem_keys)
    if len(rows) != count:
        raise ValueError(f"poem_keys len {count} != rows len {len(rows)}")
    if dims <= 0 or dims % 32 != 0:
        raise ValueError(f"dims must be a positive multiple of 32: {dims}")

    code_row_bytes = dims // 8
    key_to_idx: dict[str, int] = {}
    unique_keys_bytes: list[bytes] = []
    key_indices: list[int] = []
    for key in poem_keys:
        idx = key_to_idx.get(key)
        if idx is None:
            kb = key.encode("utf-8")
            if len(kb) > 0xFFFF:
                raise ValueError(f"Poem key exceeds uint16 UTF-8 length: {len(kb)}")
            idx = len(unique_keys_bytes)
            key_to_idx[key] = idx
            unique_keys_bytes.append(kb)
        key_indices.append(idx)

    keys_section_bytes = sum(2 + len(b) for b in unique_keys_bytes)
    keys_end = 32 + keys_section_bytes
    pad = _align4(keys_end) - keys_end

    flags = MNV1_FLAG_HAS_INT8 if include_int8_rescore else 0
    out = bytearray()
    out.extend(MNV1_MAGIC)
    out.extend(
        struct.pack(
            "<7I",
            MNV1_VERSION,
            count,
            dims,
            flags,
            len(unique_keys_bytes),
            keys_section_bytes,
            0,
        )
    )
    for kb in unique_keys_bytes:
        out.extend(struct.pack("<H", len(kb)))
        out.extend(kb)
    if pad:
        out.extend(b"\x00" * pad)
    if count:
        out.extend(struct.pack(f"<{count}I", *key_indices))
    for code_bytes, _s, _q in rows:
        if len(code_bytes) != code_row_bytes:
            raise ValueError(
                f"code_bytes len {len(code_bytes)} != expected {code_row_bytes}"
            )
        out.extend(code_bytes)
    if include_int8_rescore:
        for _c, scale_bytes, _q in rows:
            if len(scale_bytes) != 4:
                raise ValueError(f"scale_bytes len {len(scale_bytes)} != expected 4")
            out.extend(scale_bytes)
        for _c, _s, q_bytes in rows:
            if len(q_bytes) != dims:
                raise ValueError(f"q_bytes len {len(q_bytes)} != expected {dims}")
            out.extend(q_bytes)
    return bytes(out)


def _extract_bert_chunks(
    db_path: Path,
    *,
    doc_prefix: str = "search_document: ",
    max_chunks_per_poem: int = 2,
) -> tuple[list[str], list[str]]:
    """Reads `(poem_keys, texts)` for BERT indexing in deterministic `ORDER BY id`."""
    conn, tmp_path = _open_db(db_path)
    try:
        rows = conn.execute(
            "SELECT poem_key, title, body FROM poems ORDER BY id"
        ).fetchall()
    finally:
        conn.close()
        if tmp_path is not None and tmp_path.exists():
            tmp_path.unlink()

    poem_keys: list[str] = []
    texts: list[str] = []
    for poem_key, title, body in rows:
        t = (title or "").strip()
        b = (body or "").strip()
        if b:
            poem_keys.append(poem_key)
            texts.append(f"{doc_prefix}{t}\n{b[:1000]}")
            if max_chunks_per_poem >= 2 and len(b) > 1400:
                poem_keys.append(poem_key)
                texts.append(f"{doc_prefix}{t}\n{b[1000:2200]}")
        else:
            poem_keys.append(poem_key)
            texts.append(f"{doc_prefix}{t}")
    return poem_keys, texts


def _load_prev_vector_cache(
    prev_db: Path,
    prev_vectors: Path,
    *,
    output_dims: int,
    doc_prefix: str,
    max_chunks_per_poem: int,
    include_int8_rescore: bool,
) -> dict[bytes, tuple[bytes, bytes, bytes]]:
    """Builds a `blake2b(chunk_text) -> raw_mnv1_row` cache from a previous release."""
    try:
        raw = (
            gzip.open(prev_vectors, "rb").read()
            if prev_vectors.suffix == ".gz"
            else prev_vectors.read_bytes()
        )
        decoded_keys, prev_dims, has_int8, prev_rows = decode_mnv1(raw)
    except Exception as exc:
        print(
            f"  ! Ignoring previous vector cache ({prev_vectors}): {exc}",
            file=sys.stderr,
        )
        return {}

    if prev_dims != output_dims:
        print(
            f"  ! Ignoring previous vector cache: dims {prev_dims} != {output_dims}",
            file=sys.stderr,
        )
        return {}
    if include_int8_rescore and not has_int8:
        print(
            "  ! Ignoring previous vector cache: missing int8 rescore data",
            file=sys.stderr,
        )
        return {}

    try:
        prev_keys, prev_texts = _extract_bert_chunks(
            prev_db,
            doc_prefix=doc_prefix,
            max_chunks_per_poem=max_chunks_per_poem,
        )
    except Exception as exc:
        print(
            f"  ! Ignoring previous DB cache ({prev_db}): {exc}",
            file=sys.stderr,
        )
        return {}

    if prev_keys != decoded_keys:
        print(
            f"  ! Ignoring previous vector cache: poem_keys mismatch "
            f"(db={len(prev_keys)} vs vec={len(decoded_keys)})",
            file=sys.stderr,
        )
        return {}

    cache: dict[bytes, tuple[bytes, bytes, bytes]] = {}
    for text, row in zip(prev_texts, prev_rows):
        digest = hashlib.blake2b(text.encode("utf-8"), digest_size=16).digest()
        if digest not in cache:
            if include_int8_rescore:
                cache[digest] = row
            else:
                cache[digest] = (row[0], b"", b"")
    return cache


def build_bert_vector_index(
    model_id: str,
    db_path: Path,
    vec_out: Path,
    *,
    model_id_name: str = DEFAULT_BERT_MODEL_FILENAME,
    output_dims: int = 320,
    doc_prefix: str = "search_document: ",
    max_seq_length: int = 192,
    max_chunks_per_poem: int = 2,
    batch_size: int = 64,
    quantize_cpu: bool = False,
    include_int8_rescore: bool = True,
    prev_db: Path | None = None,
    prev_vectors: Path | None = None,
) -> dict[str, object]:
    """Encodes poems in db_path with a SentenceTransformer BERT model into MNV1.

    When both `prev_db` and `prev_vectors` are provided and valid, unchanged
    chunks are reused losslessly without running neural inference.
    """
    poem_keys, texts = _extract_bert_chunks(
        db_path,
        doc_prefix=doc_prefix,
        max_chunks_per_poem=max_chunks_per_poem,
    )

    cache: dict[bytes, tuple[bytes, bytes, bytes]] = {}
    if prev_db is not None and prev_vectors is not None:
        if prev_db.exists() and prev_vectors.exists():
            cache = _load_prev_vector_cache(
                prev_db,
                prev_vectors,
                output_dims=output_dims,
                doc_prefix=doc_prefix,
                max_chunks_per_poem=max_chunks_per_poem,
                include_int8_rescore=include_int8_rescore,
            )

    rows_out: list[tuple[bytes, bytes, bytes] | None] = [None] * len(texts)
    miss_indices: list[int] = []
    if cache:
        for i, text in enumerate(texts):
            digest = hashlib.blake2b(text.encode("utf-8"), digest_size=16).digest()
            hit = cache.get(digest)
            if hit is not None:
                rows_out[i] = hit
            else:
                miss_indices.append(i)
    else:
        miss_indices = list(range(len(texts)))

    reused = len(texts) - len(miss_indices)
    print(
        f"  Vector cache: reused={reused:,} / {len(texts):,} chunks "
        f"(to_encode={len(miss_indices):,})"
    )

    if miss_indices:
        import numpy as np  # type: ignore[import-not-found]
        import torch  # type: ignore[import-not-found]
        from sentence_transformers import SentenceTransformer  # type: ignore[import-not-found]

        torch.set_num_threads(max(1, os.cpu_count() or 4))
        model = SentenceTransformer(model_id, device="cpu")
        model.max_seq_length = max_seq_length
        if quantize_cpu:
            model[0].auto_model = torch.ao.quantization.quantize_dynamic(
                model[0].auto_model,
                {torch.nn.Linear},
                dtype=torch.qint8,
            )

        # Sort misses by text length to minimize padding overhead on CPU.
        order = sorted(miss_indices, key=lambda i: len(texts[i]))
        sorted_texts = [texts[i] for i in order]
        embs_sorted = model.encode(
            sorted_texts,
            batch_size=batch_size,
            show_progress_bar=True,
            convert_to_numpy=True,
            normalize_embeddings=True,
        ).astype(np.float32)

        hidden_size = embs_sorted.shape[1]
        if output_dims < hidden_size or output_dims % 32 != 0:
            raise ValueError(
                f"output_dims ({output_dims}) must be >= {hidden_size} and multiple of 32"
            )

        padded = np.zeros((len(order), output_dims), dtype=np.float32)
        padded[:, :hidden_size] = embs_sorted
        norms = np.linalg.norm(padded, axis=1, keepdims=True)
        inv_norms = np.where(norms > 0.0, 1.0 / np.maximum(norms, 1e-30), 0.0)
        normed = padded * inv_norms

        bits = (normed >= 0.0).astype(np.uint8)
        packed = np.packbits(
            bits.reshape(len(order), output_dims // 8, 8), axis=2, bitorder="little"
        )
        codes = (
            packed.reshape(len(order), output_dims // 32, 4)
            .view("<u4")
            .reshape(len(order), output_dims // 32)
        )
        if include_int8_rescore:
            scales, q = _quantize_matrix_int8(normed)
        else:
            scales = None
            q = None

        for sorted_pos, orig_idx in enumerate(order):
            c_bytes = codes[sorted_pos].tobytes()
            if include_int8_rescore and scales is not None and q is not None:
                s_bytes = scales[sorted_pos].tobytes()
                q_bytes = q[sorted_pos].tobytes()
            else:
                s_bytes = b""
                q_bytes = b""
            rows_out[orig_idx] = (c_bytes, s_bytes, q_bytes)

    final_rows: list[tuple[bytes, bytes, bytes]] = []
    for row in rows_out:
        if row is None:
            raise RuntimeError("Missing encoded vector row")
        final_rows.append(row)

    payload = encode_mnv1_raw(
        poem_keys,
        output_dims,
        final_rows,
        include_int8_rescore=include_int8_rescore,
    )
    vec_out.parent.mkdir(parents=True, exist_ok=True)
    with gzip.open(vec_out, "wb", compresslevel=6) as f:
        f.write(payload)

    return {
        "file": vec_out.name,
        "size": vec_out.stat().st_size,
        "sha256": _sha256_file(vec_out),
        "model_id": model_id_name,
        "dims": output_dims,
        "count": len(poem_keys),
        "has_int8_rescore": include_int8_rescore,
    }


def main(argv: Sequence[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Export MNE1/MNB1 embedding models and build MNV1 vector indexes."
    )
    parser.add_argument("--export-model", action="store_true")
    parser.add_argument("--model-type", choices=("bert", "static"), default="bert")
    parser.add_argument("--model-id", default=None)
    parser.add_argument("--dims", type=int, default=256)
    parser.add_argument("--output-dims", type=int, default=320)
    parser.add_argument("--max-positions", type=int, default=128)
    parser.add_argument("--query-prefix", default="search_query: ")
    parser.add_argument("--doc-prefix", default="search_document: ")
    parser.add_argument("--max-seq-length", type=int, default=192)
    parser.add_argument("--max-chunks-per-poem", type=int, default=2)
    parser.add_argument("--batch-size", type=int, default=64)
    parser.add_argument("--quantize-cpu", action="store_true")
    parser.add_argument("--vocab-limit", type=int, default=135_000)
    parser.add_argument("--model-out", default=None)
    parser.add_argument(
        "--model-file",
        default=None,
        help="Path to an existing MNE1/MNB1 (.bin or .bin.gz) model file.",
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
    parser.add_argument(
        "--prev-db",
        default=None,
        help="Previous corpus SQLite DB (.db or .db.gz) for incremental BERT caching (--db mode).",
    )
    parser.add_argument(
        "--prev-vectors",
        default=None,
        help="Previous MNV1 vector index (.bin or .bin.gz) for incremental BERT caching (--db mode).",
    )
    parser.add_argument(
        "--prev-dir",
        default=None,
        help="Directory holding previous <lang>.db(.gz) and <lang>.vec.bin.gz for incremental BERT caching.",
    )
    parser.add_argument("--update-manifest", default=None)
    args = parser.parse_args(argv)

    is_bert = args.model_type == "bert"
    model_id = args.model_id or (
        DEFAULT_BERT_MODEL_ID if is_bert else DEFAULT_MODEL_ID
    )
    default_out = os.path.join(
        "assets",
        "database",
        DEFAULT_BERT_MODEL_FILENAME if is_bert else DEFAULT_MODEL_FILENAME,
    )
    model_path = Path(args.model_file or args.model_out or default_out)
    model_info: dict[str, object] | None = None

    if args.export_model:
        if is_bert:
            print(
                f"Exporting BERT {model_id} -> {model_path} "
                f"(output_dims={args.output_dims}, max_pos={args.max_positions})..."
            )
            model_info = export_bert_model_from_hf(
                model_id,
                model_path,
                output_dims=args.output_dims,
                max_positions=args.max_positions,
                query_prefix=args.query_prefix,
            )
        else:
            print(
                f"Exporting static {model_id} -> {model_path} "
                f"({args.dims}d, vocab<={args.vocab_limit})..."
            )
            model_info = export_model_from_hf(
                model_id,
                model_path,
                dims=args.dims,
                vocab_limit=args.vocab_limit,
            )
        print(f"  ✓ Exported {model_info['size']} bytes (sha256={model_info['sha256']})")

    def _index_one(
        db_path: Path,
        vec_out: Path,
        *,
        prev_db: Path | None = None,
        prev_vectors: Path | None = None,
    ) -> dict[str, object]:
        if is_bert:
            return build_bert_vector_index(
                model_id,
                db_path,
                vec_out,
                model_id_name=model_path.name,
                output_dims=args.output_dims,
                doc_prefix=args.doc_prefix,
                max_seq_length=args.max_seq_length,
                max_chunks_per_poem=args.max_chunks_per_poem,
                batch_size=args.batch_size,
                quantize_cpu=args.quantize_cpu,
                include_int8_rescore=not args.no_int8_rescore,
                prev_db=prev_db,
                prev_vectors=prev_vectors,
            )
        model = StaticModel.from_file(model_path)
        return build_vector_index(
            model,
            db_path,
            vec_out,
            model_id=model_path.name,
            include_int8_rescore=not args.no_int8_rescore,
        )

    vector_infos: dict[str, dict[str, object]] = {}
    if args.db and args.vec_out:
        db_path = Path(args.db)
        vec_out = Path(args.vec_out)
        prev_db = Path(args.prev_db) if args.prev_db else None
        prev_vec = Path(args.prev_vectors) if args.prev_vectors else None
        print(f"Indexing {db_path} -> {vec_out}...")
        info = _index_one(db_path, vec_out, prev_db=prev_db, prev_vectors=prev_vec)
        lang = (
            db_path.name.replace(".db.zst", "")
            .replace(".db.gz", "")
            .replace(".db", "")
        )
        vector_infos[lang] = info
        print(f"  ✓ Indexed {info['count']} vectors ({info['size']} bytes)")
    elif args.languages:
        db_dir = Path(args.db_dir)
        prev_dir = Path(args.prev_dir) if args.prev_dir else None
        for lang in [item.strip() for item in args.languages.split(",") if item.strip()]:
            candidates = [
                db_dir / f"{lang}.db",
                db_dir / f"{lang}.db.zst",
                db_dir / f"{lang}.db.gz",
            ]
            db_path = next((cand for cand in candidates if cand.exists()), None)
            if db_path is None:
                print(
                    f"  ! Skipping {lang}: none of {[str(c) for c in candidates]} found",
                    file=sys.stderr,
                )
                continue
            vec_out = db_dir / f"{lang}.vec.bin.gz"
            prev_db = None
            prev_vec = None
            if prev_dir is not None:
                prev_candidates = [
                    prev_dir / f"{lang}.db.zst",
                    prev_dir / f"{lang}.db.gz",
                    prev_dir / f"{lang}.db",
                ]
                cand_db = next(
                    (cand for cand in prev_candidates if cand.exists()), None
                )
                cand_vec = prev_dir / f"{lang}.vec.bin.gz"
                if cand_db is not None and cand_vec.exists():
                    prev_db = cand_db
                    prev_vec = cand_vec
            print(f"Indexing {lang} ({db_path}) -> {vec_out}...")
            info = _index_one(db_path, vec_out, prev_db=prev_db, prev_vectors=prev_vec)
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
