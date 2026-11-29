#!/usr/bin/env python3
"""Research-only masked T5-base conversion. No network or production registration.

The official Stable Audio conditioner supplies an attention mask and zeros padded
embeddings. Compare the converted encoder with PyTorch before writing a pass report.
"""
import argparse
import hashlib
import json
from pathlib import Path

import coremltools as ct
import numpy as np
import torch
from transformers import AutoTokenizer, T5EncoderModel

SOURCE_REVISION = "a9723ea7f1b39c1eae772870f3b547bf6ef7e6c1"
WEIGHTS_SHA256 = "a90903540cc02cbeb7ff9f823f1a80eb778c7e22426a0e620b01c77a5ec8f5b4"


def digest(path):
    h = hashlib.sha256()
    with path.open("rb") as stream:
        while data := stream.read(1024 * 1024):
            h.update(data)
    return h.hexdigest()


class MaskedEncoder(torch.nn.Module):
    def __init__(self, encoder):
        super().__init__()
        self.encoder = encoder

    def forward(self, input_ids, attention_mask):
        hidden = self.encoder(input_ids=input_ids, attention_mask=attention_mask).last_hidden_state
        return hidden * attention_mask.unsqueeze(-1).float()


def encode(tokenizer, prompt):
    ids = tokenizer.encode(prompt, add_special_tokens=True, truncation=False)
    if not 1 <= len(ids) <= 64:
        raise ValueError(f"Audio prompt needs {len(ids)} tokens; limit is 64. Nothing was truncated.")
    return {"input_ids": np.array([ids + [0] * (64 - len(ids))], dtype=np.int32),
            "attention_mask": np.array([[1] * len(ids) + [0] * (64 - len(ids))], dtype=np.int32)}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    if args.output.exists():
        parser.error("Choose a new output path; preserve previous conversions.")
    lock = json.loads(Path(__file__).with_name("source-lock.json").read_text())["t5_source"]
    if lock["revision"] != SOURCE_REVISION:
        raise ValueError("Text-encoder source revision mismatch")
    for item in lock["files"]:
        path = args.source / item["name"]
        if path.stat().st_size != item["bytes"] or digest(path) != item["sha256"]:
            raise ValueError(f"Text-encoder source hash mismatch: {item['name']}")
    torch.set_num_threads(2)
    encoder, loading = T5EncoderModel.from_pretrained(args.source, local_files_only=True,
        use_safetensors=True, output_loading_info=True)
    if loading["missing_keys"] or loading["mismatched_keys"] or loading["error_msgs"]:
        raise ValueError(f"Incomplete text encoder: {loading}")
    if any(not name.startswith(("decoder.", "lm_head.")) for name in loading["unexpected_keys"]):
        raise ValueError("Unexpected non-decoder source weights")
    wrapper = MaskedEncoder(encoder.float().eval()).eval()
    tokenizer = AutoTokenizer.from_pretrained(args.source, local_files_only=True)
    prompts = ["Rain falls on a quiet lake.", "Birds singing in a forest.",
               "A dog barks beside a waterfall.", "Gentle waves and wind around a sailboat.",
               "Footsteps on gravel, then a metal door closes."]
    example = encode(tokenizer, prompts[0])
    with torch.no_grad():
        traced = torch.jit.trace(wrapper, tuple(torch.from_numpy(example[key]) for key in example))
    model = ct.convert(traced,
        inputs=[ct.TensorType(name=key, shape=(1, 64), dtype=np.int32) for key in example],
        outputs=[ct.TensorType(name="text_embeddings", dtype=np.float32)],
        minimum_deployment_target=ct.target.iOS17,
        compute_precision=ct.precision.FLOAT32, compute_units=ct.ComputeUnit.CPU_ONLY)
    model.short_description = "Research candidate: masked T5-base for Stable Audio Open Small. Not device-validated."
    model.user_defined_metadata["source_repository"] = "google-t5/t5-base"
    model.user_defined_metadata["source_revision"] = SOURCE_REVISION
    model.user_defined_metadata["conditioning"] = "64 tokens including EOS; attention mask; zero padded outputs"
    args.output.parent.mkdir(parents=True, exist_ok=True)
    model.save(str(args.output))
    cases = []
    for prompt in prompts:
        inputs = encode(tokenizer, prompt)
        with torch.no_grad():
            reference = wrapper(*(torch.from_numpy(inputs[key]) for key in inputs)).numpy()
        actual = model.predict(inputs)["text_embeddings"]
        if actual.shape != (1, 64, 768) or not np.isfinite(actual).all():
            raise ValueError("Invalid Core ML text embedding")
        delta = actual.astype(np.float64) - reference.astype(np.float64)
        error = {"max_abs": float(np.max(np.abs(delta))), "rmse": float(np.sqrt(np.mean(delta ** 2)))}
        if error["max_abs"] > 0.002 or error["rmse"] > 0.0002:
            raise ValueError(f"Encoder parity failed: {error}")
        if np.any(actual[inputs["attention_mask"] == 0] != 0):
            raise ValueError("Padding is not zero")
        cases.append({"prompt": prompt, "ids": inputs["input_ids"].tolist(), **error})
    report = {"status": "passed", "scope": "Mac CPU masked text-encoder parity only; not audio or iPhone validation",
              "source_revision": SOURCE_REVISION, "weights_sha256": WEIGHTS_SHA256,
              "tokenizer_sha256": digest(args.source / "spiece.model"), "cases": cases}
    args.output.with_suffix(".parity.json").write_text(json.dumps(report, indent=2) + "\n")
    print(json.dumps(report), flush=True)


if __name__ == "__main__":
    main()
