#!/usr/bin/env python3
"""Compare Core ML audio components with the licensed original checkpoint.

Runs locally without network access. Imports unmodified upstream DiT source;
extracts exact duration/decoder definitions to avoid unrelated training imports.
This is numerical validation on the Mac, not iPhone or perceptual validation.
"""
import argparse
import ast
import gc
import hashlib
import importlib
import json
import math
import sys
import time
import types
import typing
from pathlib import Path

import coremltools as ct
import numpy as np
import torch
from einops import rearrange
from safetensors import safe_open

SHA256 = "0ee8b9edbe3104cb079dd163b62589d67d9c321ea8942cbbd81e6f7d3f390be2"


def digest(path):
    h = hashlib.sha256()
    with path.open("rb") as f:
        while data := f.read(1024 * 1024):
            h.update(data)
    return h.hexdigest()


def reference_modules(root):
    # Package initializers import training callbacks/factories. Bypass only those
    # initializers; every inference class/function body is upstream code.
    for name, relative in [("stable_audio_tools", ""), ("stable_audio_tools.models", "models"),
                           ("stable_audio_tools.models.lora", "models/lora")]:
        package = types.ModuleType(name)
        package.__path__ = [str(root / "stable_audio_tools" / relative)]
        sys.modules[name] = package
    lora = sys.modules["stable_audio_tools.models.lora"]
    lm = importlib.import_module("stable_audio_tools.models.lora.model")
    lu = importlib.import_module("stable_audio_tools.models.lora.utils")
    lora.LoRAParametrization = lm.LoRAParametrization
    lora.set_lora_strength = lm.set_lora_strength
    for name in ["has_lora", "enable_lora", "disable_lora", "filter_lora_layers"]:
        setattr(lora, name, getattr(lu, name))
    dit = importlib.import_module("stable_audio_tools.models.dit")
    blocks = importlib.import_module("stable_audio_tools.models.blocks")
    namespace = dict(torch=torch, nn=torch.nn, Tensor=torch.Tensor, tp=typing,
                     Union=typing.Union, List=typing.List, Literal=typing.Literal,
                     rearrange=rearrange, math=math, pi=math.pi,
                     weight_norm=torch.nn.utils.weight_norm,
                     SnakeBeta=blocks.SnakeBeta, ResidualUnit=blocks.ResidualUnit)
    from alias_free_torch import Activation1d
    namespace["Activation1d"] = Activation1d
    for filename, names in [
        ("adp.py", {"LearnedPositionalEmbedding", "TimePositionalEmbedding", "NumberEmbedder"}),
        ("autoencoders.py", {"WNConv1d", "WNConvTranspose1d", "get_activation", "DecoderBlock", "OobleckDecoder"})]:
        path = root / "stable_audio_tools/models" / filename
        tree = ast.parse(path.read_text(), filename=str(path))
        selected = [n for n in tree.body if isinstance(n, (ast.ClassDef, ast.FunctionDef)) and n.name in names]
        if {n.name for n in selected} != names:
            raise ValueError(f"Missing upstream definitions: {filename}")
        exec(compile(ast.Module(body=selected, type_ignores=[]), str(path), "exec"), namespace)
    return dit.DiffusionTransformer, namespace


def strict_load(model, checkpoint, prefix):
    with safe_open(checkpoint, framework="pt", device="cpu") as source:
        state = {key[len(prefix):]: source.get_tensor(key) for key in source.keys() if key.startswith(prefix)}
    model.load_state_dict(state, strict=True)
    return model.float().eval()


def metrics(actual, expected):
    actual, expected = np.asarray(actual, np.float64), np.asarray(expected, np.float64)
    if actual.shape != expected.shape or not np.isfinite(actual).all() or not np.isfinite(expected).all():
        raise ValueError("Invalid comparison tensors")
    delta = actual - expected
    rmse = float(np.sqrt(np.mean(delta ** 2)))
    rms = float(np.sqrt(np.mean(expected ** 2)))
    return dict(max_abs=float(np.max(np.abs(delta))), rmse=rmse, reference_rms=rms,
                relative_rmse=rmse / max(rms, 1e-12))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source", type=Path, required=True)
    parser.add_argument("--checkpoint", type=Path, required=True)
    parser.add_argument("--models", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    if digest(args.checkpoint) != SHA256:
        raise ValueError("Original checkpoint SHA-256 mismatch")
    if args.output.exists():
        raise ValueError("Preserve previous reports; choose a new output")
    torch.set_num_threads(2)
    torch.manual_seed(42)
    dit_type, reference = reference_modules(args.source)
    report = dict(status="running", checkpoint_sha256=SHA256,
                  scope="Mac CPU numerical checks; no perceptual or iPhone acceptance", cases=[])

    def record(component, case, actual, expected, relative_limit):
        error = metrics(actual, expected)
        entry = dict(component=component, case=case, **error,
                     relative_rmse_limit=relative_limit, passed=error["relative_rmse"] <= relative_limit)
        report["cases"].append(entry)
        print(json.dumps(entry), flush=True)
        args.output.write_text(json.dumps(report, indent=2) + "\n")

    number = strict_load(reference["NumberEmbedder"](features=768), args.checkpoint,
                         "conditioner.conditioners.seconds_total.embedder.")
    ml = ct.models.MLModel(str(args.models / "StableAudioNumberEmbedder.mlpackage"), compute_units=ct.ComputeUnit.CPU_ONLY)
    for seconds in [2, 5, 9]:
        x = np.array([seconds / 256], np.float16)
        with torch.inference_mode():
            expected = number(torch.from_numpy(x.astype(np.float32))).numpy()
        record("duration", seconds, ml.predict({"normalized_seconds": x})["seconds_embedding"], expected, 0.005)
    del number, ml
    gc.collect()

    # Use real masked text conditioning and original duration weights in the DiT check.
    from transformers import AutoTokenizer
    tokenizer = AutoTokenizer.from_pretrained(args.models.parent / "t5-source", local_files_only=True)
    ids = tokenizer.encode("Gentle waves lap against a small sailboat on a quiet lake.", truncation=False)
    if len(ids) > 64:
        raise ValueError("Prompt overflow")
    ml = ct.models.MLModel(str(args.models / "StableAudioT5MaskedFP32.mlpackage"), compute_units=ct.ComputeUnit.CPU_ONLY)
    text = ml.predict({"input_ids": np.array([ids + [0] * (64 - len(ids))], np.int32),
                       "attention_mask": np.array([[1] * len(ids) + [0] * (64 - len(ids))], np.int32)})["text_embeddings"]
    del ml, tokenizer
    gc.collect()
    global_embed = expected.astype(np.float32)  # Last duration case: nine seconds.
    cross = np.concatenate([text, global_embed[:, None, :]], axis=1).astype(np.float32)
    dit = strict_load(dit_type(io_channels=64, embed_dim=1024, depth=16, num_heads=8,
                     cond_token_dim=768, global_cond_dim=768, diffusion_objective="rf_denoiser",
                     transformer_type="continuous_transformer", attn_kwargs={"qk_norm": "ln"}),
                     args.checkpoint, "model.model.")
    print("Original DiT weights loaded strictly", flush=True)
    ml = ct.models.MLModel(str(args.models / "StableAudioDiT_FP32.mlpackage"), compute_units=ct.ComputeUnit.CPU_ONLY)
    rng = np.random.Generator(np.random.PCG64(42))
    latent = rng.standard_normal((1, 64, 256), dtype=np.float32)
    for step in range(8):
        current, following = np.float32(1 - step / 8), np.float32(1 - (step + 1) / 8)
        inputs = dict(latent=latent, timestep=np.array([current], np.float32), cross_attn_cond=cross, global_embed=global_embed)
        actual = ml.predict(inputs)["velocity"]
        with torch.inference_mode():
            expected = dit(torch.from_numpy(latent), torch.from_numpy(inputs["timestep"]),
                           cross_attn_cond=torch.from_numpy(cross), global_embed=torch.from_numpy(global_embed),
                           cfg_scale=1.0, use_checkpointing=False).numpy()
        record("dit", step + 1, actual, expected, 0.001)
        latent = (1 - following) * (latent - current * actual) + following * rng.standard_normal(latent.shape, dtype=np.float32)
    np.save(args.output.with_suffix(".latent.npy"), latent)
    del ml, dit, text, cross
    gc.collect()

    decoder = strict_load(reference["OobleckDecoder"](out_channels=2, channels=128, c_mults=[1, 2, 4, 8, 16],
                          strides=[2, 4, 4, 8, 8], latent_dim=64, use_snake=True, final_tanh=False),
                          args.checkpoint, "pretransform.model.decoder.")
    # Fold weight normalization as the published conversion does. Values are
    # unchanged mathematically; this avoids keeping training parametrizations.
    for module in decoder.modules():
        if hasattr(module, "weight_g"):
            torch.nn.utils.remove_weight_norm(module)
    rounded = latent.astype(np.float16)
    with torch.inference_mode():
        expected = decoder(torch.from_numpy(rounded.astype(np.float32))).numpy()
    del decoder
    gc.collect()
    ml = ct.models.MLModel(str(args.models / "StableAudioVAEDecoder.mlpackage"), compute_units=ct.ComputeUnit.CPU_ONLY)
    actual = ml.predict({"latent": rounded})["audio"]
    record("decoder", "nine-second-latent", actual, expected, 0.02)
    report["status"] = "passed" if all(case["passed"] for case in report["cases"]) else "failed"
    report["source_sha256"] = {name: digest(args.source / "stable_audio_tools/models" / name)
        for name in ["dit.py", "transformer.py", "blocks.py", "adp.py", "autoencoders.py"]}
    args.output.write_text(json.dumps(report, indent=2) + "\n")
    print(report["status"], flush=True)
    if report["status"] != "passed":
        sys.exit(1)


if __name__ == "__main__":
    main()
