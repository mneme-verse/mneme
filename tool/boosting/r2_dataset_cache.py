#!/usr/bin/env python3
"""Private Cloudflare R2 cache helper for the boosting benchmark dataset.

Stores and restores compressed corpus bundles (manifest.jsonl + WAV files)
under `boosting-bench/<version>/` inside `CLOUDFLARE_R2_CACHE_BUCKET` using
Cloudflare's R2 REST API (same credentials convention as `tool/sync_r2_assets.sh`).
"""

from __future__ import annotations

import argparse
import hashlib
import os
import sys
import tarfile
from pathlib import Path

import requests


def _r2_url(account_id: str, bucket: str, key: str) -> str:
    return (
        f"https://api.cloudflare.com/client/v4/accounts/{account_id}"
        f"/r2/buckets/{bucket}/objects/{key}"
    )


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def pack_corpus(corpus_dir: Path, out_tar: Path) -> str:
    out_tar.parent.mkdir(parents=True, exist_ok=True)
    with tarfile.open(out_tar, "w:gz") as tf:
        for rel_name in ("manifest.jsonl", "manifest_summary.json"):
            p = corpus_dir / rel_name
            if p.exists():
                tf.add(p, arcname=rel_name)
        wav_dir = corpus_dir / "wav"
        if wav_dir.exists():
            tf.add(wav_dir, arcname="wav")
    return sha256_file(out_tar)


def unpack_corpus(tar_path: Path, corpus_dir: Path) -> None:
    corpus_dir.mkdir(parents=True, exist_ok=True)
    with tarfile.open(tar_path, "r:gz") as tf:
        tf.extractall(corpus_dir, filter="data")


def _get_env_creds() -> tuple[str, str, str]:
    token = os.environ.get("CLOUDFLARE_API_TOKEN", "").strip()
    account = os.environ.get("CLOUDFLARE_ACCOUNT_ID", "").strip()
    bucket = os.environ.get("CLOUDFLARE_R2_CACHE_BUCKET", "").strip()
    missing = [
        name
        for name, val in (
            ("CLOUDFLARE_API_TOKEN", token),
            ("CLOUDFLARE_ACCOUNT_ID", account),
            ("CLOUDFLARE_R2_CACHE_BUCKET", bucket),
        )
        if not val
    ]
    if missing:
        raise SystemExit(f"Missing required environment variables: {', '.join(missing)}")
    return token, account, bucket


def upload_object(key: str, src: Path, content_type: str = "application/gzip") -> None:
    token, account, bucket = _get_env_creds()
    url = _r2_url(account, bucket, key)
    headers = {
        "Authorization": f"Bearer {token}",
        "Content-Type": content_type,
    }
    with src.open("rb") as f:
        resp = requests.put(url, headers=headers, data=f, timeout=600)
    if not resp.ok:
        raise RuntimeError(f"R2 PUT {key} failed: HTTP {resp.status_code} {resp.text[:300]}")


def download_object(key: str, dst: Path) -> bool:
    token, account, bucket = _get_env_creds()
    url = _r2_url(account, bucket, key)
    headers = {"Authorization": f"Bearer {token}"}
    with requests.get(url, headers=headers, stream=True, timeout=600) as resp:
        if resp.status_code == 404:
            return False
        if not resp.ok:
            raise RuntimeError(f"R2 GET {key} failed: HTTP {resp.status_code}")
        dst.parent.mkdir(parents=True, exist_ok=True)
        with dst.open("wb") as f:
            for chunk in resp.iter_content(chunk_size=1024 * 1024):
                if chunk:
                    f.write(chunk)
    return True


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="cmd", required=True)

    p_up = sub.add_parser("upload", help="Pack and upload corpus dir to private R2 cache")
    p_up.add_argument("--corpus-dir", required=True, type=Path)
    p_up.add_argument("--prefix", default="boosting-bench/v1")
    p_up.add_argument("--name", default="corpus.tar.gz")

    p_dn = sub.add_parser("download", help="Download and unpack corpus from private R2 cache")
    p_dn.add_argument("--corpus-dir", required=True, type=Path)
    p_dn.add_argument("--prefix", default="boosting-bench/v1")
    p_dn.add_argument("--name", default="corpus.tar.gz")

    args = parser.parse_args()
    key = f"{args.prefix.rstrip('/')}/{args.name}"
    sha_key = f"{key}.sha256"

    if args.cmd == "upload":
        tmp_tar = args.corpus_dir.parent / args.name
        digest = pack_corpus(args.corpus_dir, tmp_tar)
        sha_file = tmp_tar.with_suffix(tmp_tar.suffix + ".sha256")
        sha_file.write_text(f"{digest}  {args.name}\n", encoding="utf-8")
        print(f"Uploading {key} ({tmp_tar.stat().st_size / (1024 * 1024):.1f} MB, sha256={digest[:12]}...)...")
        upload_object(key, tmp_tar, "application/gzip")
        upload_object(sha_key, sha_file, "text/plain")
        print(f"Uploaded {key}")
        return 0

    tmp_tar = args.corpus_dir.parent / args.name
    sha_file = tmp_tar.with_suffix(tmp_tar.suffix + ".sha256")
    if not download_object(key, tmp_tar):
        print(f"Cache miss: {key}", file=sys.stderr)
        return 1
    if download_object(sha_key, sha_file):
        expected = sha_file.read_text(encoding="utf-8").split()[0]
        actual = sha256_file(tmp_tar)
        if actual != expected:
            raise RuntimeError(f"SHA-256 mismatch for {key}: expected {expected}, got {actual}")
    unpack_corpus(tmp_tar, args.corpus_dir)
    print(f"Restored {key} into {args.corpus_dir}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
