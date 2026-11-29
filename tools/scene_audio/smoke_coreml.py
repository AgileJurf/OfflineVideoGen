#!/usr/bin/env python3
"""Research-only local audio smoke test; never used by the iOS app.

Uses a separately validated masked T5 conversion and the published Core ML DiT,
duration embedder and decoder. This is not full checkpoint parity or device proof.
No network calls or fallback audio are present. Output is a separate WAV artifact.
"""
import argparse
import gc
import json
import resource
import time
import wave
from pathlib import Path

import coremltools as ct
import numpy as np
from transformers import AutoTokenizer


def finite(value, shape):
    value = np.asarray(value, dtype=np.float32)
    if value.shape != shape or not np.isfinite(value).all():
        raise ValueError(f"Non-finite or incorrectly shaped tensor: {value.shape}; expected {shape}")
    return value


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--models", type=Path, required=True)
    parser.add_argument("--tokenizer", type=Path, required=True)
    parser.add_argument("--t5", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--prompt", default="Gentle waves lap against a small sailboat on a quiet lake.")
    parser.add_argument("--seconds", type=int, default=2, choices=range(2, 10))
    parser.add_argument("--seed", type=int, default=42)
    args = parser.parse_args()
    if args.output.exists():
        parser.error("Preserve previous output; choose a new filename.")
    parity = json.loads(args.t5.with_suffix(".parity.json").read_text())
    if parity["status"] != "passed":
        raise ValueError("A passing masked T5 parity report is required")
    tokenizer = AutoTokenizer.from_pretrained(args.tokenizer, local_files_only=True)
    ids = tokenizer.encode(args.prompt, add_special_tokens=True, truncation=False)
    if not 1 <= len(ids) <= 64:
        raise ValueError(f"Audio prompt needs {len(ids)} tokens; limit is 64. Nothing was truncated.")
    del tokenizer
    gc.collect()
    started = time.monotonic()
    events = []

    def record(event, **fields):
        data = {"event": event, "elapsed_seconds": time.monotonic() - started,
                "process_maxrss_bytes_mac": resource.getrusage(resource.RUSAGE_SELF).ru_maxrss, **fields}
        events.append(data)
        print(json.dumps(data), flush=True)

    def load(path):
        before = time.monotonic()
        model = ct.models.MLModel(str(path), compute_units=ct.ComputeUnit.CPU_ONLY)
        record("model_loaded", model=path.name, seconds=time.monotonic() - before)
        return model

    t5 = load(args.t5)
    inputs = {"input_ids": np.array([ids + [0] * (64 - len(ids))], np.int32),
              "attention_mask": np.array([[1] * len(ids) + [0] * (64 - len(ids))], np.int32)}
    text = finite(t5.predict(inputs)["text_embeddings"], (1, 64, 768))
    del t5
    gc.collect()
    record("text_encoded", token_count=len(ids))
    number = load(args.models / "StableAudioNumberEmbedder.mlpackage")
    seconds = finite(number.predict({"normalized_seconds": np.array([args.seconds / 256], np.float16)})["seconds_embedding"], (1, 768))
    del number
    gc.collect()
    cross = np.concatenate([text, seconds[:, None, :]], axis=1)
    dit = load(args.models / "StableAudioDiT_FP32.mlpackage")
    # Pin our RNG explicitly. It is reproducible within this prototype, not a
    # claim of matching the upstream PyTorch RNG for the same integer seed.
    rng = np.random.Generator(np.random.PCG64(args.seed))
    latent = rng.standard_normal((1, 64, 256), dtype=np.float32)
    schedule = np.linspace(1, 0, 9, dtype=np.float32)
    for step, (current, following) in enumerate(zip(schedule[:-1], schedule[1:]), 1):
        before = time.monotonic()
        velocity = finite(dit.predict({"latent": latent, "timestep": np.array([current], np.float32),
            "cross_attn_cond": cross, "global_embed": seconds})["velocity"], latent.shape)
        denoised = latent - current * velocity
        noise = rng.standard_normal(latent.shape, dtype=np.float32)
        latent = finite((1 - following) * denoised + following * noise, latent.shape)
        record("pingpong_step", step=step, steps=8, seconds=time.monotonic() - before,
               latent_rms=float(np.sqrt(np.mean(latent.astype(np.float64) ** 2))))
    del dit, cross, text
    gc.collect()
    decoder = load(args.models / "StableAudioVAEDecoder.mlpackage")
    decoder_latent = latent.astype(np.float16)
    if not np.isfinite(decoder_latent).all():
        raise ValueError("Latent overflow when converting to the decoder's required Float16 input")
    waveform = finite(decoder.predict({"latent": decoder_latent})["audio"], (1, 2, 524288))
    del decoder
    gc.collect()
    waveform = waveform[0, :, :args.seconds * 44100]
    peak = float(np.max(np.abs(waveform)))
    rms = float(np.sqrt(np.mean(waveform.astype(np.float64) ** 2)))
    if not np.isfinite(peak) or peak < 1e-6:
        raise ValueError("The candidate produced no usable waveform")
    # Same peak-normalization policy as the upstream example; it is recorded,
    # never used to turn NaN/Inf into a superficially valid output.
    pcm = np.clip(waveform / peak, -1, 1).T
    pcm = (pcm * 32767).astype("<i2")
    args.output.parent.mkdir(parents=True, exist_ok=True)
    with wave.open(str(args.output), "wb") as output:
        output.setnchannels(2); output.setsampwidth(2); output.setframerate(44100)
        output.writeframes(pcm.tobytes())
    record("waveform_saved", pre_normalization_peak=peak, pre_normalization_rms=rms)
    report = {"status": "waveform-produced-awaiting-listening-and-reference-parity",
              "environment": "Mac CPU research prototype; NOT iPhone validation", "prompt": args.prompt,
              "seed": args.seed, "rng": "NumPy PCG64", "sampler": "pingpong-linear-8",
              "guidance": 1, "seconds": args.seconds, "sample_rate": 44100, "channels": 2,
              "model_source": "john-rocky/CoreML-Models stable-audio-v1; masked T5 converted locally",
              "events": events}
    args.output.with_suffix(".json").write_text(json.dumps(report, indent=2) + "\n")


if __name__ == "__main__":
    main()
