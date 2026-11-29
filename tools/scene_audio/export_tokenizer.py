#!/usr/bin/env python3
"""Export verified T5 vocabulary and exact official audio-tokenizer fixtures."""
import argparse
import base64
import hashlib
import json
from pathlib import Path
from sentencepiece import sentencepiece_model_pb2
from transformers import AutoTokenizer

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--source", type=Path, required=True)
parser.add_argument("--output", type=Path, required=True)
args = parser.parse_args()
blob = (args.source / "spiece.model").read_bytes()
sha = hashlib.sha256(blob).hexdigest()
assert sha == "d60acb128cf7b7f2536e8f38a5b18a05535c9e14c7a355904270e15b0945ea86"
model = sentencepiece_model_pb2.ModelProto()
model.ParseFromString(blob)
normalizer = model.normalizer_spec
assert model.trainer_spec.model_type == 1 and not model.trainer_spec.byte_fallback
assert normalizer.add_dummy_prefix and normalizer.remove_extra_whitespaces and normalizer.escape_whitespaces
assert not model.trainer_spec.treat_whitespace_as_suffix
assert all(piece.type in [1, 2, 3] for piece in model.pieces)
tokenizer = AutoTokenizer.from_pretrained(args.source, local_files_only=True)
data = {"schemaVersion": 1, "sourceSHA256": sha, "reference": type(tokenizer).__name__ + "; transformers 4.44.2",
        "normalizer": {"name": normalizer.name, "precompiledCharsmap": base64.b64encode(normalizer.precompiled_charsmap).decode(),
                       "addDummyPrefix": True, "removeExtraWhitespaces": True, "escapeWhitespaces": True},
        "vocabulary": [{"text": piece.piece, "score": piece.score, "type": piece.type} for piece in model.pieces],
        "addedTokens": [{"id": key, **value.__getstate__()} for key, value in tokenizer.added_tokens_decoder.items()],
        "unknownID": model.trainer_spec.unk_id, "eosID": model.trainer_spec.eos_id, "paddingID": model.trainer_spec.pad_id}
args.output.mkdir(parents=True, exist_ok=True)
(args.output / "sentencepiece-native.json").write_text(json.dumps(data, ensure_ascii=False, separators=(",", ":")) + "\n")
prompts = ["Gentle waves lap against a small sailboat on a quiet lake.", "Rain falls on a quiet lake.",
           "A samurai walks through Tokyo.", "Footsteps on gravel, then a metal door closes.",
           "Birds sing. Wind rustles the leaves.", "Dog barking!", "", "  \t\n", "Café café Ｒａｉｎ…",
           "東京の雨", "風吹雨打", "🌊🌧️ boat", "Rain\u00a0and\u2009wind", "raining\n\n thunder\t rain",
           "<extra_id_0> rain", "rain</s>", "rain <pad> wind", "rain<unk>wind", "a<extra_id_99>b",
           "<extra_id_0><extra_id_1>", "Á É ﬀ ①", "5-second sound, 24 FPS", "\u0001rain\u0000",
           "A" * 150, "sailboat " * 30]
prompts += ["A" * count for count in [4, 30, 50, 70, 90, 110]]
prompts += [left + middle + right for left, right in [("rain", "wind"), ("雨", "東京"), ("", "")]
            for middle in ["<unk>", "<pad>", "</s>", "<extra_id_0>", " <extra_id_99> ", "\u200b", "\u00a0", "\t"]]
cases = []
for prompt in prompts:
    ids = tokenizer.encode(prompt, add_special_tokens=True, truncation=False)
    if len(ids) <= 128:
        cases.append(dict(text=prompt, ids=ids + [0] * (128 - len(ids)), count=len(ids)))
(args.output / "tokenizer-fixtures.json").write_text(json.dumps(dict(cases=cases), ensure_ascii=False, indent=2) + "\n")
print(json.dumps(dict(tokenizer=type(tokenizer).__name__, added=len(data["addedTokens"]), cases=len(cases))))
