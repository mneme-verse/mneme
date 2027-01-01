#!/usr/bin/env python3
"""Single-GPU RTX 4090 fine-tuning for Pokka 1.1 (Mini 91M or Flagship 421M) on Russian poetry.

Preserves all critical Pokka 1.1 release invariants:
  1. Single-pass B=1 parity (`text_dropout=0.0`, `voice_dropout=0.0`) because released Pokka 1.1
     checkpoints are already distilled to `cfg=1.0`.
  2. Exact `pokka-vocos` latent scaling compatibility: freezes `flow_lm.emb_mean`,
     `flow_lm.emb_std`, and `flow_lm.bos_emb` (`update_stats=False`).
  3. Strong EOS calibration (`eos_pos_weight=8.0`, `eos_loss_weight=0.15`) + exact `+1` tail
     frame padding (`mask[:, T] == False`) so clips never cut off early or ramble.
  4. Russian poetry focus: source-balanced speaker-pair sampling (`librivox_poetry=0.45`,
     `ruls=0.30`, `common_voice=0.25`) + 85/10/5 stress dropout via Pokka v5's atomic stressed
     Russian vowel tokens (`а́`, `е́`, `и́`, `о́`, `у́`, `ы́`, `э́`, `ю́`, `я́`).
  5. Direct `export_bundle.py` compatibility: every exported `model.safetensors` combines EMA
     `flow_lm.*` weights with the base checkpoint's frozen `mimi.*` tensors.
"""

from __future__ import annotations

import argparse
import json
import math
import random
import sys
import time
from pathlib import Path
from typing import TYPE_CHECKING, Any

if TYPE_CHECKING:
    import numpy as np
    import torch

SCRIPT_DIR = Path(__file__).resolve().parent
if str(SCRIPT_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPT_DIR))

from pokka_ru_data import (  # noqa: E402
    DEFAULT_SOURCE_WEIGHTS,
    MimiShardStore,
    SourceBalancedSpeakerSampler,
    apply_ru_stress_policy,
    collate_pokka_batch,
    select_voice_prompt_crop,
    strip_stress_marks,
)

VARIANT_DEFAULTS: dict[str, dict[str, Any]] = {
    "mini": {
        "model_config_rel": "training/configs/model_mini_12l_native_v2.yaml",
        "batch_size": 16,
        "grad_accum": 2,
        "lr": 2.0e-5,
        "min_lr": 2.0e-6,
        "steps": 6000,
        "warmup_steps": 300,
    },
    "pokka": {
        "model_config_rel": "training/configs/model_421m_v51.yaml",
        "batch_size": 4,
        "grad_accum": 8,
        "lr": 1.0e-5,
        "min_lr": 1.0e-6,
        "steps": 6000,
        "warmup_steps": 300,
    },
}


def _add_repo_paths(pokka_repo: Path, pocket_tts_repo: Path) -> None:
    pocket_s = str(pocket_tts_repo.resolve())
    if pocket_s not in sys.path:
        sys.path.insert(0, pocket_s)
    pokka_s = str(pokka_repo.resolve())
    if pokka_s not in sys.path:
        sys.path.append(pokka_s)


def parse_source_weights(spec: str) -> dict[str, float]:
    """Parse `librivox_poetry=0.45,ruls=0.30,common_voice=0.25` into a dict."""
    if not spec.strip():
        return dict(DEFAULT_SOURCE_WEIGHTS)
    out: dict[str, float] = {}
    for item in spec.split(","):
        item = item.strip()
        if not item:
            continue
        if "=" not in item:
            raise ValueError(f"Expected key=value in --source-weights, got {item!r}")
        k, v = item.split("=", 1)
        out[k.strip().lower()] = float(v.strip())
    return out


def cosine_lr(step: int, *, total_steps: int, warmup_steps: int, lr: float, min_lr: float) -> float:
    if step <= 0:
        return lr / max(1, warmup_steps)
    if warmup_steps > 0 and step < warmup_steps:
        return lr * (step / warmup_steps)
    if total_steps <= warmup_steps:
        return min_lr
    prog = min(1.0, max(0.0, (step - warmup_steps) / (total_steps - warmup_steps)))
    return min_lr + 0.5 * (lr - min_lr) * (1.0 + math.cos(math.pi * prog))


class CachedRuTokenizer:
    """Fast Russian tokenizer wrapper over `PokkaV5Frontend` with full/plain token caching."""

    def __init__(self, pokka_repo: Path):
        from pokka.frontend.frontend import PokkaV5Frontend

        tok_path = pokka_repo / "pokka" / "frontend" / "tokenizer-v5.json"
        assets_dir = pokka_repo / "pokka" / "frontend" / "assets"
        self.frontend = PokkaV5Frontend(tokenizer_path=tok_path, assets_dir=assets_dir)
        self._full_cache: dict[str, list[int]] = {}
        self._plain_cache: dict[str, list[int]] = {}

    def encode_full(self, text: str) -> list[int]:
        ids = self._full_cache.get(text)
        if ids is None:
            ids = list(self.frontend.encode("ru", text, allow_overrides=True))
            self._full_cache[text] = ids
        return ids

    def encode_plain(self, text: str) -> list[int]:
        ids = self._plain_cache.get(text)
        if ids is None:
            plain = strip_stress_marks(text)
            ids = list(self.frontend.encode("ru", plain, allow_overrides=True))
            self._plain_cache[text] = ids
        return ids

    def encode_with_policy(
        self,
        text: str,
        rng: random.Random,
        *,
        full_prob: float,
        partial_prob: float,
        partial_word_keep: float = 0.5,
    ) -> list[int]:
        aug, mode = apply_ru_stress_policy(
            text,
            rng,
            full_prob=full_prob,
            partial_prob=partial_prob,
            partial_word_keep=partial_word_keep,
        )
        if mode == "full":
            return self.encode_full(text)
        if mode == "plain":
            return self.encode_plain(text)
        return list(self.frontend.encode("ru", aug, allow_overrides=True))


def build_trainable_pokka(
    init_checkpoint: Path,
    model_config: Path,
    pokka_repo: Path,
    device: torch.device,
    *,
    eos_pos_weight: float = 8.0,
    eos_loss_weight: float = 0.15,
    input_latent_noise_std: float = 0.10,
    flow_batch_multiplier: int = 2,
    freeze_stats_and_bos: bool = True,
):
    """Load Pokka v5 `FlowLMModel` into `TrainableTTS` while preserving B=1 & Vocos parity."""
    import safetensors.torch
    import torch
    import pocket_tts.modules.transformer as _tr
    from pocket_tts.models.flow_lm import FlowLMModel
    from pocket_tts.modules.attention import _build_prefix_lm_dense_mask
    from training.args import TrainArgs
    from training.modules.builders import load_model_config
    from training.modules.model import TrainableTTS
    from training.modules.samplers import build_flow

    if device.type != "cuda":
        _tr.make_prefix_lm_block_mask = _build_prefix_lm_dense_mask

    cfg = load_model_config(str(model_config), {})
    tok_raw = str(cfg.flow_lm.lookup_table.tokenizer_path)
    if not Path(tok_raw).is_file():
        cand = pokka_repo / tok_raw
        if not cand.is_file():
            cand = pokka_repo / "pokka" / "frontend" / "tokenizer-v5.json"
        if cand.is_file():
            cfg.flow_lm.lookup_table.tokenizer_path = str(cand.resolve())

    fl = FlowLMModel.from_pydantic_config(
        cfg.flow_lm, latent_dim=32, insert_bos_before_voice=True
    )
    fl.speaker_proj_weight = torch.nn.Parameter(
        torch.zeros((cfg.flow_lm.transformer.d_model, 32), dtype=torch.float32)
    )

    raw = safetensors.torch.load_file(str(init_checkpoint))
    fl_state = {k.removeprefix("flow_lm."): v for k, v in raw.items() if k.startswith("flow_lm.")}
    mimi_tensors = {k: v.clone().cpu() for k, v in raw.items() if k.startswith("mimi.")}
    del raw

    fl.load_state_dict(fl_state, strict=True)
    if freeze_stats_and_bos:
        for name in ("emb_mean", "emb_std", "bos_emb"):
            param = getattr(fl, name, None)
            if isinstance(param, torch.Tensor):
                param.requires_grad_(False)

    train_args = TrainArgs(
        model_config=str(model_config),
        text_dropout=0.0,
        voice_dropout=0.0,
        input_latent_noise_std=float(input_latent_noise_std),
        flow_batch_multiplier=int(flow_batch_multiplier),
        eos_loss_weight=float(eos_loss_weight),
        eos_pos_weight=float(eos_pos_weight),
    )
    flow = build_flow("lsd")
    tts = TrainableTTS(fl, flow, train_args).to(device)
    return tts, mimi_tensors


def export_pokka_safetensors(
    out_path: Path,
    flow_lm: torch.nn.Module,
    mimi_tensors: dict[str, torch.Tensor],
    ema_shadow: dict[str, torch.Tensor] | None = None,
) -> Path:
    """Export canonical Pokka `model.safetensors` (`flow_lm.*` + base `mimi.*`) atomically."""
    import safetensors.torch
    import torch

    out_path.parent.mkdir(parents=True, exist_ok=True)
    tensors: dict[str, torch.Tensor] = {}

    for k, v in flow_lm.state_dict().items():
        ema_key = f"flow_lm.{k}"
        if ema_shadow is not None and ema_key in ema_shadow:
            src = ema_shadow[ema_key]
        elif ema_shadow is not None and k in ema_shadow:
            src = ema_shadow[k]
        else:
            src = v
        tensors[f"flow_lm.{k}"] = src.detach().to(device="cpu", dtype=torch.float32).contiguous()

    for k, v in mimi_tensors.items():
        tensors[k] = v.detach().to(device="cpu").contiguous()

    tmp = out_path.with_suffix(".safetensors.tmp")
    safetensors.torch.save_file(tensors, str(tmp))
    tmp.replace(out_path)
    return out_path


class SimpleEMA:
    """FP32 exponential moving average over trainable parameters."""

    def __init__(self, model: torch.nn.Module, decay: float = 0.998):
        self.decay = float(decay)
        self.shadow: dict[str, torch.Tensor] = {
            k: p.detach().clone().float() for k, p in model.named_parameters() if p.requires_grad
        }
        self._backup: dict[str, torch.Tensor] | None = None

    def update(self, model: torch.nn.Module) -> None:
        import torch

        with torch.no_grad():
            named = dict(model.named_parameters())
            alpha = 1.0 - self.decay
            for k, sh in self.shadow.items():
                p = named.get(k)
                if p is not None:
                    sh.lerp_(p.detach().float(), alpha)

    def apply_to(self, model: torch.nn.Module) -> None:
        import torch

        with torch.no_grad():
            self._backup = {}
            for k, p in model.named_parameters():
                if k in self.shadow:
                    self._backup[k] = p.detach().clone()
                    p.copy_(self.shadow[k].to(device=p.device, dtype=p.dtype))

    def restore(self, model: torch.nn.Module) -> None:
        import torch

        if self._backup is None:
            return
        with torch.no_grad():
            for k, p in model.named_parameters():
                if k in self._backup:
                    p.copy_(self._backup[k])
        self._backup = None

    def state_dict(self) -> dict[str, torch.Tensor]:
        return {k: v.cpu() for k, v in self.shadow.items()}

    def load_state_dict(self, state: dict[str, torch.Tensor]) -> None:
        import torch

        for k, v in state.items():
            if k in self.shadow:
                self.shadow[k].copy_(v.to(device=self.shadow[k].device, dtype=torch.float32))


def prepare_batch_tensors(
    store: MimiShardStore,
    pairs: list[tuple[int, int]],
    tokenizer: CachedRuTokenizer,
    rng: random.Random,
    device: torch.device,
    *,
    full_prob: float,
    partial_prob: float,
    min_voice_frames: int = 25,
    max_voice_frames: int = 62,
):
    import torch

    lats: list[np.ndarray] = []
    voices: list[np.ndarray] = []
    toks: list[list[int]] = []

    for tgt_idx, vp_idx in pairs:
        c = store.clips[tgt_idx]
        lats.append(store.get_latent(tgt_idx))
        vp_raw = store.get_voice(vp_idx)
        voices.append(
            select_voice_prompt_crop(
                vp_raw, rng, min_frames=min_voice_frames, max_frames=max_voice_frames
            )
        )
        toks.append(
            tokenizer.encode_with_policy(
                c.text, rng, full_prob=full_prob, partial_prob=partial_prob
            )
        )

    lat_np, mask_np, voice_np, vc_np, tok_nps = collate_pokka_batch(lats, voices, toks)
    lat_t = torch.from_numpy(lat_np).to(device=device, non_blocking=True)
    mask_t = torch.from_numpy(mask_np).to(device=device, non_blocking=True)
    voice_t = torch.from_numpy(voice_np).to(device=device, non_blocking=True)
    vc_t = torch.from_numpy(vc_np).to(device=device, non_blocking=True)
    tok_ts = [torch.from_numpy(t).to(device=device, non_blocking=True) for t in tok_nps]
    return lat_t, mask_t, tok_ts, voice_t, vc_t


def build_fixed_val_pairs(val_store: MimiShardStore, max_items: int = 256) -> list[tuple[int, int]]:
    """Build deterministic `(target, same_speaker_prompt)` pairs over `val_store`."""
    by_spk: dict[str, list[int]] = {}
    for idx, c in enumerate(val_store.clips):
        by_spk.setdefault(c.speaker_id, []).append(idx)

    pairs: list[tuple[int, int]] = []
    for idx, c in enumerate(val_store.clips[:max_items]):
        same = by_spk[c.speaker_id]
        if len(same) > 1:
            pos = same.index(idx)
            vp_idx = same[(pos + 1) % len(same)]
        else:
            vp_idx = idx
        pairs.append((idx, vp_idx))
    return pairs


def evaluate_val(
    tts,
    val_store: MimiShardStore,
    val_pairs: list[tuple[int, int]],
    tokenizer: CachedRuTokenizer,
    device: torch.device,
    *,
    batch_size: int = 8,
    use_amp: bool = True,
    seed: int = 1234,
) -> dict[str, float]:
    import torch

    was_training = tts.training
    tts.eval()

    cpu_state = torch.get_rng_state()
    cuda_state = torch.cuda.get_rng_state(device) if device.type == "cuda" else None
    torch.manual_seed(seed)
    val_rng = random.Random(seed)

    tot_loss = 0.0
    tot_flow = 0.0
    tot_eos = 0.0
    tot_frames = 0.0
    try:
        with torch.no_grad():
            for i in range(0, len(val_pairs), batch_size):
                sub = val_pairs[i : i + batch_size]
                lat_t, mask_t, tok_ts, voice_t, vc_t = prepare_batch_tensors(
                    val_store,
                    sub,
                    tokenizer,
                    val_rng,
                    device,
                    full_prob=1.0,
                    partial_prob=0.0,
                )
                with torch.autocast(device.type, dtype=torch.bfloat16, enabled=use_amp):
                    loss, metrics = tts(
                        lat_t,
                        mask_t,
                        tok_ts,
                        voice_t,
                        update_stats=False,
                        num_voice_prompt_frames=vc_t,
                    )
                w = float(mask_t.sum().item())
                tot_loss += float(loss.detach().item()) * w
                tot_flow += float(metrics.get("flow_loss", loss).detach().item()) * w
                tot_eos += float(metrics.get("eos_loss", torch.zeros(())).detach().item()) * w
                tot_frames += w
    finally:
        torch.set_rng_state(cpu_state)
        if cuda_state is not None:
            torch.cuda.set_rng_state(cuda_state, device)
        if was_training:
            tts.train()

    denom = max(1.0, tot_frames)
    return {
        "loss": tot_loss / denom,
        "flow_loss": tot_flow / denom,
        "eos_loss": tot_eos / denom,
    }


def save_trainer_state(
    out_dir: Path,
    *,
    step: int,
    tts,
    optimizer: torch.optim.Optimizer,
    ema: SimpleEMA,
    best_val_loss: float,
) -> Path:
    import torch

    path = out_dir / "latest_trainer.pt"
    tmp = out_dir / ".latest_trainer.pt.tmp"
    torch.save(
        {
            "step": step,
            "model": {k: v.detach().cpu() for k, v in tts.flow_lm.state_dict().items()},
            "optimizer": optimizer.state_dict(),
            "ema": ema.state_dict(),
            "best_val_loss": best_val_loss,
        },
        tmp,
    )
    tmp.replace(path)
    return path


def parse_args(argv: list[str] | None = None) -> argparse.Namespace:
    ap = argparse.ArgumentParser(description="Fine-tune Pokka 1.1 (Mini 91M or 421M) on Russian poetry")
    ap.add_argument("--variant", choices=["mini", "pokka"], default="mini")
    ap.add_argument("--init-checkpoint", type=Path, required=True, help="Base Pokka model.safetensors")
    ap.add_argument("--model-config", type=Path, default=None, help="Override Pokka YAML config")
    ap.add_argument("--train-shards", type=Path, required=True)
    ap.add_argument("--val-shards", type=Path, required=True)
    ap.add_argument("--out-dir", type=Path, required=True)
    ap.add_argument("--pokka-repo", type=Path, required=True)
    ap.add_argument("--pocket-tts-repo", type=Path, required=True)

    ap.add_argument("--steps", type=int, default=None)
    ap.add_argument("--batch-size", type=int, default=None)
    ap.add_argument("--grad-accum", type=int, default=None)
    ap.add_argument("--lr", type=float, default=None)
    ap.add_argument("--min-lr", type=float, default=None)
    ap.add_argument("--warmup-steps", type=int, default=None)
    ap.add_argument("--weight-decay", type=float, default=0.01)
    ap.add_argument("--grad-clip", type=float, default=1.0)
    ap.add_argument("--ema-decay", type=float, default=0.998)

    ap.add_argument("--eos-pos-weight", type=float, default=8.0)
    ap.add_argument("--eos-loss-weight", type=float, default=0.15)
    ap.add_argument("--input-latent-noise-std", type=float, default=0.10)
    ap.add_argument("--flow-batch-multiplier", type=int, default=2)

    ap.add_argument(
        "--source-weights",
        default="librivox_poetry=0.45,ruls=0.30,common_voice=0.25",
        help="Sampling shares by source (e.g. librivox_poetry=0.45,ruls=0.30,common_voice=0.25)",
    )
    ap.add_argument("--speaker-power", type=float, default=0.5)
    ap.add_argument("--stress-full-prob", type=float, default=0.85)
    ap.add_argument("--stress-partial-prob", type=float, default=0.10)

    ap.add_argument("--log-every", type=int, default=25)
    ap.add_argument("--val-every", type=int, default=250)
    ap.add_argument("--save-every", type=int, default=1000)
    ap.add_argument("--val-max-items", type=int, default=256)
    ap.add_argument("--seed", type=int, default=42)
    ap.add_argument("--resume", action="store_true", help="Resume from out-dir/latest_trainer.pt if present")
    ap.add_argument("--no-amp", action="store_true")
    return ap.parse_args(argv)


def main(argv: list[str] | None = None) -> None:
    import numpy as np
    import torch

    args = parse_args(argv)
    _add_repo_paths(args.pokka_repo, args.pocket_tts_repo)

    defaults = VARIANT_DEFAULTS[args.variant]
    model_config = args.model_config or (args.pokka_repo / defaults["model_config_rel"])
    steps = args.steps if args.steps is not None else defaults["steps"]
    batch_size = args.batch_size if args.batch_size is not None else defaults["batch_size"]
    grad_accum = args.grad_accum if args.grad_accum is not None else defaults["grad_accum"]
    lr = args.lr if args.lr is not None else defaults["lr"]
    min_lr = args.min_lr if args.min_lr is not None else defaults["min_lr"]
    warmup_steps = args.warmup_steps if args.warmup_steps is not None else defaults["warmup_steps"]

    args.out_dir.mkdir(parents=True, exist_ok=True)
    device = torch.device("cuda" if torch.cuda.is_available() else "cpu")
    use_amp = (device.type == "cuda") and (not args.no_amp)

    if device.type == "cuda":
        torch.backends.cuda.matmul.allow_tf32 = True
        torch.backends.cudnn.allow_tf32 = True

    random.seed(args.seed)
    np.random.seed(args.seed)
    torch.manual_seed(args.seed)
    if device.type == "cuda":
        torch.cuda.manual_seed_all(args.seed)

    print(
        f"[train] variant={args.variant} device={device} amp={use_amp} "
        f"steps={steps} bs={batch_size}x{grad_accum} (eff={batch_size * grad_accum}) "
        f"lr={lr:.1e}->{min_lr:.1e} warmup={warmup_steps}",
        flush=True,
    )

    train_store = MimiShardStore(args.train_shards, preload_ram=True)
    val_store = MimiShardStore(args.val_shards, preload_ram=True)
    source_weights = parse_source_weights(args.source_weights)
    sampler = SourceBalancedSpeakerSampler(
        train_store.clips,
        source_weights=source_weights,
        speaker_power=args.speaker_power,
    )
    val_pairs = build_fixed_val_pairs(val_store, max_items=args.val_max_items)
    print(f"[data] train={sampler.summary()}", flush=True)
    print(f"[data] val_pairs={len(val_pairs)}", flush=True)

    tokenizer = CachedRuTokenizer(args.pokka_repo)
    tts, mimi_tensors = build_trainable_pokka(
        args.init_checkpoint,
        model_config,
        args.pokka_repo,
        device,
        eos_pos_weight=args.eos_pos_weight,
        eos_loss_weight=args.eos_loss_weight,
        input_latent_noise_std=args.input_latent_noise_std,
        flow_batch_multiplier=args.flow_batch_multiplier,
        freeze_stats_and_bos=True,
    )

    trainable_params = [p for p in tts.parameters() if p.requires_grad]
    n_trainable = sum(p.numel() for p in trainable_params)
    n_total = sum(p.numel() for p in tts.parameters())
    print(
        f"[model] loaded {args.init_checkpoint} | trainable={n_trainable/1e6:.2f}M / {n_total/1e6:.2f}M "
        f"(emb_mean/emb_std/bos_emb frozen for Vocos parity)",
        flush=True,
    )

    optimizer = torch.optim.AdamW(
        trainable_params,
        lr=lr,
        betas=(0.9, 0.95),
        weight_decay=args.weight_decay,
    )
    ema = SimpleEMA(tts, decay=args.ema_decay)

    start_step = 0
    best_val_loss = float("inf")
    resume_path = args.out_dir / "latest_trainer.pt"
    if args.resume and resume_path.is_file():
        ckpt = torch.load(resume_path, map_location="cpu", weights_only=True)
        tts.flow_lm.load_state_dict(ckpt["model"], strict=True)
        optimizer.load_state_dict(ckpt["optimizer"])
        ema.load_state_dict(ckpt["ema"])
        start_step = int(ckpt["step"])
        best_val_loss = float(ckpt.get("best_val_loss", float("inf")))
        print(f"[resume] Resumed from {resume_path} at step={start_step} (best_val={best_val_loss:.5f})", flush=True)

    # Save run config for reproducibility.
    (args.out_dir / "train_config.json").write_text(
        json.dumps(
            {
                "variant": args.variant,
                "init_checkpoint": str(args.init_checkpoint),
                "model_config": str(model_config),
                "steps": steps,
                "batch_size": batch_size,
                "grad_accum": grad_accum,
                "lr": lr,
                "min_lr": min_lr,
                "warmup_steps": warmup_steps,
                "eos_pos_weight": args.eos_pos_weight,
                "eos_loss_weight": args.eos_loss_weight,
                "input_latent_noise_std": args.input_latent_noise_std,
                "source_weights": source_weights,
                "stress_full_prob": args.stress_full_prob,
                "stress_partial_prob": args.stress_partial_prob,
            },
            indent=2,
        ),
        encoding="utf-8",
    )

    # Baseline validation before fine-tuning (step 0) so improvements are directly measurable.
    if start_step == 0:
        base_val = evaluate_val(
            tts, val_store, val_pairs, tokenizer, device, batch_size=min(8, batch_size), use_amp=use_amp
        )
        print(
            f"[val step 000000] loss={base_val['loss']:.5f} "
            f"flow={base_val['flow_loss']:.5f} eos={base_val['eos_loss']:.5f} (baseline)",
            flush=True,
        )
        best_val_loss = base_val["loss"]

    train_rng = random.Random(args.seed + start_step * 997)
    metrics_log = args.out_dir / "metrics.jsonl"
    tts.train()

    t_window = time.perf_counter()
    acc_loss = 0.0
    acc_flow = 0.0
    acc_eos = 0.0
    acc_steps = 0

    for step in range(start_step + 1, steps + 1):
        cur_lr = cosine_lr(
            step, total_steps=steps, warmup_steps=warmup_steps, lr=lr, min_lr=min_lr
        )
        for pg in optimizer.param_groups:
            pg["lr"] = cur_lr

        optimizer.zero_grad(set_to_none=True)
        step_loss = 0.0
        step_flow = 0.0
        step_eos = 0.0

        for _ in range(grad_accum):
            pairs = sampler.sample_batch_indices(batch_size, train_rng)
            lat_t, mask_t, tok_ts, voice_t, vc_t = prepare_batch_tensors(
                train_store,
                pairs,
                tokenizer,
                train_rng,
                device,
                full_prob=args.stress_full_prob,
                partial_prob=args.stress_partial_prob,
            )
            with torch.autocast(device.type, dtype=torch.bfloat16, enabled=use_amp):
                loss, m = tts(
                    lat_t,
                    mask_t,
                    tok_ts,
                    voice_t,
                    update_stats=False,
                    num_voice_prompt_frames=vc_t,
                )
                scaled = loss / grad_accum

            scaled.backward()
            step_loss += float(loss.detach().item()) / grad_accum
            step_flow += float(m.get("flow_loss", loss).detach().item()) / grad_accum
            step_eos += float(m.get("eos_loss", torch.zeros(())).detach().item()) / grad_accum

        grad_norm = float(torch.nn.utils.clip_grad_norm_(trainable_params, args.grad_clip).item())
        optimizer.step()
        ema.update(tts)

        acc_loss += step_loss
        acc_flow += step_flow
        acc_eos += step_eos
        acc_steps += 1

        if step % args.log_every == 0 or step == 1:
            dt = time.perf_counter() - t_window
            sps = acc_steps / max(dt, 1e-6)
            eta_m = (steps - step) / max(sps, 1e-6) / 60.0
            print(
                f"[step {step:06d}/{steps}] loss={acc_loss/acc_steps:.5f} "
                f"flow={acc_flow/acc_steps:.5f} eos={acc_eos/acc_steps:.5f} "
                f"gnorm={grad_norm:.2f} lr={cur_lr:.2e} ({sps:.2f} it/s, ETA={eta_m:.1f}m)",
                flush=True,
            )
            with metrics_log.open("a", encoding="utf-8") as mf:
                mf.write(
                    json.dumps(
                        {
                            "type": "train",
                            "step": step,
                            "loss": round(acc_loss / acc_steps, 6),
                            "flow_loss": round(acc_flow / acc_steps, 6),
                            "eos_loss": round(acc_eos / acc_steps, 6),
                            "grad_norm": round(grad_norm, 4),
                            "lr": cur_lr,
                        }
                    )
                    + "\n"
                )
            t_window = time.perf_counter()
            acc_loss = acc_flow = acc_eos = 0.0
            acc_steps = 0

        if step % args.val_every == 0 or step == steps:
            ema.apply_to(tts)
            val_m = evaluate_val(
                tts, val_store, val_pairs, tokenizer, device, batch_size=min(8, batch_size), use_amp=use_amp
            )
            ema.restore(tts)

            is_best = val_m["loss"] < best_val_loss
            if is_best:
                best_val_loss = val_m["loss"]
                export_pokka_safetensors(
                    args.out_dir / "best" / "model.safetensors",
                    tts.flow_lm,
                    mimi_tensors,
                    ema_shadow=ema.shadow,
                )
            tag = " *BEST*" if is_best else ""
            print(
                f"[val step {step:06d}] loss={val_m['loss']:.5f} "
                f"flow={val_m['flow_loss']:.5f} eos={val_m['eos_loss']:.5f}{tag}",
                flush=True,
            )
            with metrics_log.open("a", encoding="utf-8") as mf:
                mf.write(
                    json.dumps(
                        {
                            "type": "val",
                            "step": step,
                            "loss": round(val_m["loss"], 6),
                            "flow_loss": round(val_m["flow_loss"], 6),
                            "eos_loss": round(val_m["eos_loss"], 6),
                            "is_best": is_best,
                        }
                    )
                    + "\n"
                )

        if step % args.save_every == 0 or step == steps:
            ckpt_dir = args.out_dir / f"step_{step:06d}"
            out_st = export_pokka_safetensors(
                ckpt_dir / "model.safetensors",
                tts.flow_lm,
                mimi_tensors,
                ema_shadow=ema.shadow,
            )
            save_trainer_state(
                args.out_dir,
                step=step,
                tts=tts,
                optimizer=optimizer,
                ema=ema,
                best_val_loss=best_val_loss,
            )
            print(f"[ckpt] Saved EMA {out_st} + latest_trainer.pt", flush=True)

    print(f"[DONE] Best val loss: {best_val_loss:.5f} -> {args.out_dir / 'best' / 'model.safetensors'}", flush=True)


if __name__ == "__main__":
    main()
