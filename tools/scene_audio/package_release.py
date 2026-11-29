#!/usr/bin/env python3
"""Package numerically checked local models; never uploads or publishes them."""
import argparse
import hashlib
import json
import shutil
import stat
import zipfile
from pathlib import Path

def digest(path):
    h = hashlib.sha256()
    with path.open("rb") as stream:
        while data := stream.read(1024 * 1024): h.update(data)
    return h.hexdigest()

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--research", type=Path, required=True)
parser.add_argument("--output", type=Path, required=True)
args = parser.parse_args()
lock = json.loads(Path(__file__).with_name("source-lock.json").read_text())
parity = json.loads((args.research / "checkpoint-parity-1.json").read_text())
assert parity["status"] == "passed" and parity["checkpoint_sha256"] == lock["official_audio_checkpoint"]["sha256"]
assert json.loads((args.research / "models/StableAudioT5MaskedFP32.parity.json").read_text())["status"] == "passed"
assert not args.output.exists(), "Preserve prior release packages"
args.output.mkdir(parents=True)
revision = lock["observed_audio_repository_revision"]
base = "https://github.com/AgileJurf/OfflineVideoGen/releases/download/scene-audio-cpu-v1/"
archives = []
for item in lock["coreml_archives"]:
    source = args.research / "artifacts" / item["name"]
    assert source.stat().st_size == item["bytes"] and digest(source) == item["sha256"]
    name = item["name"].removesuffix(".mlpackage.zip")
    with zipfile.ZipFile(source) as z:
        for entry in z.infolist():
            p = Path(entry.filename)
            assert not p.is_absolute() and ".." not in p.parts and p.parts[0] == name + ".mlpackage"
            assert not stat.S_ISLNK(entry.external_attr >> 16)
        expanded = sum(e.file_size for e in z.infolist())
    shutil.copyfile(source, args.output / source.name)
    archives.append(dict(name=source.name, url=base + source.name, bytes=item["bytes"], expandedBytes=expanded,
                         sha256=item["sha256"], models=[name], supportFiles=[]))
support = {
    "scene-audio-runtime.json": (args.research / "Compiled/scene-audio-runtime.json").read_bytes(),
    "sentencepiece-native.json": (args.research / "tokenizer-check/tokenizer_3/sentencepiece-native.json").read_bytes(),
    "LICENSE.txt": ((args.research / "official/LICENSE").read_bytes() + b"\n\nT5-base and Google SentencePiece: Apache-2.0\n\n"
                    + Path(__file__).with_name("Apache-2.0.txt").read_bytes()),
    "Notice.txt": ("This Stability AI Model is licensed under the Stability AI Community License, Copyright © Stability AI Ltd. All Rights Reserved.\n"
                   "Powered by Stability AI\n\n"
                   "Local Frames optional scene audio; personal research/device trial.\n"
                   "Original checkpoint: stabilityai/stable-audio-open-small, revision " + revision + ".\n"
                   "Modification: conversion to Apple Core ML. DiT FP32, duration/decoder FP16. No fine-tuning.\n"
                   "DiT/duration/decoder conversions by john-rocky/CoreML-Models, stable-audio-v1 release; compared with original weights by Local Frames.\n"
                   "T5-base: google-t5/t5-base (Apache-2.0). Local Frames FP32 conversion preserves the attention mask and zero padding.\n"
                   "SentencePiece normalization/unigram algorithm: Google SentencePiece (Apache-2.0).\n"
                   "Numerical validation on Mac does not establish iPhone speed, memory limits, perceptual quality or synchronization.\n").encode(),
}
name = "StableAudioT5MaskedFP32"
archive = args.output / (name + ".mlpackage.zip")
with zipfile.ZipFile(archive, "x", compression=zipfile.ZIP_DEFLATED, compresslevel=6, allowZip64=True) as z:
    model = args.research / "models" / (name + ".mlpackage")
    for source in sorted(model.rglob("*")):
        assert not source.is_symlink()
        if source.is_file(): z.write(source, source.relative_to(model.parent).as_posix())
    for filename, data in support.items(): z.writestr(filename, data)
with zipfile.ZipFile(archive) as z: expanded = sum(e.file_size for e in z.infolist())
archives.insert(0, dict(name=archive.name, url=base + archive.name, bytes=archive.stat().st_size,
                       expandedBytes=expanded, sha256=digest(archive), models=[name], supportFiles=list(support)))
manifest = dict(schemaVersion=1, modelID="stable-audio-open-small", modelVersion="scene-audio-cpu-v1",
                weightsRevision=revision, minimumAppVersion="0.1.0", minimumFreeBytes=7_000_000_000, archives=archives)
(args.output / "scene-audio-manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")
print(json.dumps(dict(downloadBytes=sum(a["bytes"] for a in archives), expandedBytes=sum(a["expandedBytes"] for a in archives), archives=len(archives))))
