#!/usr/bin/env python3
"""Replay only upstream block0 on verified, actual Cloud first-block inputs.

Offline Float32 CPU diagnostic; no Core ML, conversion or 18-block chain. The
default auxiliary report contains reference hashes, not reference arrays. Those
comparisons remain explicitly hash-only unless referenceFile values are present.
Use --self-test for small array checks without loading models or capture files.
"""
import argparse
import hashlib
import importlib
import json
import math
from pathlib import Path
import re
import resource
import sys
import time
import traceback
import types

from check_generated_trajectory import (SOURCE_REVISION, WEIGHTS_REVISION,
    captured_path, check_hash, check_provenance, compare, digest, read_json,
    read_tensor, require)

CAPTURE_SHA256 = "75c7d43b49b448c4a62d0f5c32973c5f738ea802a52906f23578eb9083c09a27"
FIXTURE_SHA256 = "f96e148e0ebb1204d21ff5ad17de502b1c46d36df56edc7dd85e14c77197ea20"
MOTION_SHA256 = "b89af2ba645b5171aa843e8321af8ca43f9c978ed5b2ec333bd016e31c5c6f2e"
LENGTHS = [40] * 25 + [160, 640, 640]
SHAPES = {"time-embedding-input": [1, 1536], "hidden-input": [1, 2440, 1536],
          "context-input": [1, 128, 1536], "hidden-output": [1, 2440, 1536],
          "context-output": [1, 128, 1536]}
GEOMETRY = {
    "mask": ([1, 1, 2568, 2568], "d618806e97ee5e95b82d9b3372bcf266913a60b1d75a16a3965d5f4344ec73cb"),
    "cosine": ([1, 2568, 1, 32], "6768bbf313375a913cb71642efcab721a2b73680ce1b5520517b5bea6b64ed05"),
    "sine": ([1, 2568, 1, 32], "ab9cf39f7f883e6066f9f31c329d5685d2360c7bb7f3855b24fbb58d6d0b8234")}


def array_hash(value):
    import numpy as np
    return hashlib.sha256(np.ascontiguousarray(value, dtype="<f4").tobytes()).hexdigest()


def metrics(actual, reference):
    require(actual.size > 0, "Empty comparison tensor")
    result = compare(actual, reference)
    result["actualFloat32SHA256"] = array_hash(actual)
    result["bitwiseIdentical"] = result["actualFloat32SHA256"] == result["referenceFloat32SHA256"]
    return result


def split_patches(hidden, lengths):
    require(hidden.ndim == 3 and lengths and all(type(n) is int and n > 0 for n in lengths)
            and sum(lengths) == hidden.shape[1], "Invalid patch splitting geometry")
    offset = 0
    for length in lengths:
        yield hidden[:, offset:offset + length]
        offset += length


def validate_capture(directory, fixture_directory):
    report_path = captured_path(directory, "report.json")
    report = read_json(report_path)
    capture = report.get("firstBlockCapture", {})
    bindings = {"sourceRevision": SOURCE_REVISION, "weightsRevision": WEIGHTS_REVISION,
                "captureManifestSHA256": CAPTURE_SHA256, "fixtureManifestSHA256": FIXTURE_SHA256,
                "motionStageSHA256": MOTION_SHA256}
    require(type(report.get("schemaVersion")) is int and report["schemaVersion"] == 1
            and report.get("head8MatchesCapturedBitwise") is True, "Missing reproduced Cloud control")
    for name, expected in bindings.items():
        require(report.get(name) == capture.get(name) == expected, f"Capture provenance mismatch: {name}")
    for name in ("baseMetadataSHA256", "attentionMetadataSHA256"):
        value = report.get(name)
        require(isinstance(value, str) and re.fullmatch(r"[0-9a-f]{64}", value)
                and capture.get(name) == value, f"Unbound installed model metadata: {name}")
    require(capture.get("schemaVersion") == 1 and capture.get("status") == "completed"
            and capture.get("format") == "little-endian-float32-contiguous"
            and capture.get("variant") == "head8" and capture.get("unit") == 27
            and capture.get("stage") == 2 and capture.get("block") == 0
            and capture.get("timestep") == 386 and capture.get("tokenCount") == 15
            and capture.get("imageTokens") == 2440 and capture.get("totalTokens") == 2568
            and capture.get("patchTokenLengths") == LENGTHS
            and capture.get("maximumFiles") == 5
            and capture.get("maximumBytes") == capture.get("totalBytes") == 31_561_728,
            "Unexpected or incomplete first-block capture")
    names = {"head8-block00-" + key + ".f32" for key in SHAPES}
    require(isinstance(capture.get("files"), dict) and set(capture["files"]) == names,
            "First-block file inventory differs")
    arrays = {}
    for key, shape in SHAPES.items():
        name = "head8-block00-" + key + ".f32"
        item = capture["files"][name]
        require(item.get("file") == name and item.get("bytes") == math.prod(shape) * 4
                and item.get("allFinite") is True, "Invalid first-block file record")
        arrays[key] = read_tensor(directory, name, item.get("shape"), shape, item.get("sha256"))
    for name, (shape, checksum) in GEOMETRY.items():
        item = report.get("geometry", {}).get(name, {})
        require(item.get("shape") == shape and item.get("sha256") == checksum
                and item.get("allFinite") is True, f"Attention geometry differs: {name}")
    auxiliary = report.get("auxiliary", [])
    require(len(auxiliary) == 29 and [x.get("name") for x in auxiliary]
            == ["time_embedding"] + [f"patch-{i:02}" for i in range(28)], "Unexpected auxiliary records")
    require(array_hash(arrays["time-embedding-input"]) == auxiliary[0]["sha256"], "Time input differs from its actual auxiliary output")
    for patch, item in zip(split_patches(arrays["hidden-input"], LENGTHS), auxiliary[1:]):
        require(list(patch.shape) == item["shape"] and array_hash(patch) == item["sha256"],
                "Combined hidden input differs from the recorded patches")
    blocks = [x for x in report.get("blocks", []) if x.get("variant") == "head8" and x.get("index") == 0]
    require(len(blocks) == 1, "Missing or duplicate head8 block0 record")
    for key in ("hidden", "context"):
        require(blocks[0][key]["shape"] == SHAPES[key + "-output"]
                and blocks[0][key]["sha256"] == array_hash(arrays[key + "-output"]),
                "Captured block output differs from the chain record")
    fixture_path = captured_path(fixture_directory, "manifest.json")
    check_hash(fixture_path, FIXTURE_SHA256)
    fixture = read_json(fixture_path)
    require(all(fixture.get(key) == expected for key, expected in bindings.items()
                if key != "fixtureManifestSHA256"), "Original fixture provenance differs")
    motion_path = captured_path(fixture_directory, "motion-stage.json")
    check_hash(motion_path, MOTION_SHA256)
    motion = read_json(motion_path)
    context = read_tensor(fixture_directory, motion["contextFile"], motion["contextShape"],
                          SHAPES["context-input"], motion["contextSHA256"])
    require(array_hash(context) == array_hash(arrays["context-input"]), "Actual block context differs from the pinned fixture")
    return report, capture, arrays, digest(report_path)


def compare_auxiliary(arrays, reference_path):
    if reference_path is None or not reference_path.is_file():
        return {"status": "unavailable", "reason": "No saved auxiliary reference report"}
    reference = read_json(reference_path)
    require(reference.get("sourceRevision") == SOURCE_REVISION
            and reference.get("weightsRevision") == WEIGHTS_REVISION
            and reference.get("captureManifestSHA256") == CAPTURE_SHA256,
            "Auxiliary reference belongs to another capture or model")
    reference_inputs = reference.get("inputs", {})
    require(reference_inputs.get("unit") == 27 and reference_inputs.get("stage") == 2
            and reference_inputs.get("timestep") == 386 and reference_inputs.get("tokenCount") == 15,
            "Auxiliary reference belongs to another captured stage")
    refs = reference["auxiliary"]
    pairs = [("timeEmbedding", arrays["time-embedding-input"], refs["timeEmbedding"]),
             ("combinedPatches", arrays["hidden-input"], refs["combinedPatches"])]
    require(len(refs["patches"]) == 28, "Auxiliary reference patch inventory differs")
    require(all(item.get("index") == index and item.get("scale") == (0 if index < 25 else 1 if index == 25 else 2)
                for index, item in enumerate(refs["patches"])), "Auxiliary reference patch order differs")
    pairs += [(f"patch-{i:02}", value, item) for i, (value, item) in
              enumerate(zip(split_patches(arrays["hidden-input"], LENGTHS), refs["patches"]))]
    result = {"referenceReport": str(reference_path.resolve()), "referenceReportSHA256": digest(reference_path), "comparisons": {}}
    numeric = 0
    for name, value, item in pairs:
        checksum = item.get("referenceFloat32SHA256")
        require(item.get("shape") == list(value.shape) and isinstance(checksum, str)
                and re.fullmatch(r"[0-9a-f]{64}", checksum), "Invalid saved auxiliary reference")
        record = {"actualFloat32SHA256": array_hash(value), "referenceFloat32SHA256": checksum,
                  "bitwiseIdentical": array_hash(value) == checksum, "numericComparisonAvailable": False}
        if item.get("referenceFile") is not None:
            tensor = read_tensor(reference_path.parent, item["referenceFile"], item["shape"], list(value.shape), checksum)
            record.update(metrics(value, tensor), numericComparisonAvailable=True)
            numeric += 1
        result["comparisons"][name] = record
    result["status"] = "numeric-and-hash-comparisons" if numeric else "hash-only-reference-arrays-not-saved"
    result["limitation"] = "A hash mismatch gives no error magnitude; no auxiliary inference is performed."
    return result


def run_reference(source, weights, arrays, output):
    import numpy as np
    import torch
    from accelerate import init_empty_weights
    from safetensors import safe_open
    from reference_ssd_unet import streamed_weights
    torch.set_num_threads(4)
    torch.set_num_interop_threads(1)
    package = types.ModuleType("neodragon_block0_source")
    package.__path__ = [str(source / "neodragon")]
    sys.modules[package.__name__] = package
    blocks = importlib.import_module(package.__name__ + ".pyramid_mmdit.modeling_block")
    embedding = importlib.import_module(package.__name__ + ".pyramid_mmdit.modeling_embedding")
    positions = torch.cat([torch.full((length,), i, dtype=torch.float32) for i, length in enumerate(LENGTHS)])
    times = torch.cat((torch.zeros(128), positions))[None]
    attention = torch.cat((torch.ones(15), torch.zeros(113)))[None]
    allowed = torch.cat((attention, torch.ones(1, 2440)), dim=1)
    mask = ((allowed[:, :, None] == allowed[:, None, :]) & (times[:, :, None] >= times[:, None, :]))[:, None]
    rope = embedding.rope(times, 64, 10000).unsqueeze(2)
    geometry = {"mask": mask.float().numpy(), "cosine": rope[..., 0, 0].numpy(), "sine": rope[..., 1, 0].numpy()}
    for name, value in geometry.items():
        require(list(value.shape) == GEOMETRY[name][0] and array_hash(value) == GEOMETRY[name][1],
                f"Reconstructed source geometry differs from the captured native geometry: {name}")
    with init_empty_weights():
        block = blocks.JointTransformerBlock(1536, 24, 1536, qk_norm="rms_norm", context_pre_only=False).float().eval()
    checkpoint_path = weights / "diffusion_transformer_320p/diffusion_pytorch_model.safetensors"
    started = time.monotonic()
    with safe_open(checkpoint_path, framework="pt", device="cpu") as checkpoint:
        prefix = "transformer_blocks.0."
        require({key.removeprefix(prefix) for key in checkpoint.keys() if key.startswith(prefix)} == set(block.state_dict()),
                "Pinned block0 parameter keys differ")
        prefixed = types.SimpleNamespace(get_tensor=lambda key: checkpoint.get_tensor(prefix + key))
        with torch.inference_mode(), streamed_weights(block, prefixed):
            context, hidden = block(hidden_states=torch.from_numpy(arrays["hidden-input"]),
                encoder_hidden_states=torch.from_numpy(arrays["context-input"]), encoder_attention_mask=attention,
                temb=torch.from_numpy(arrays["time-embedding-input"]), attention_mask=[mask],
                hidden_length=[2440], image_rotary_emb=[rope])
    result = {"reference": "Original pinned upstream block0, all 24 heads, Float32 CPU, exact Cloud inputs",
              "torch": torch.__version__, "threads": 4, "interopThreads": 1,
              "forwardSeconds": time.monotonic() - started, "outputs": {}}
    for name, tensor in [("hidden", hidden), ("context", context)]:
        require(tensor is not None, "Original block0 omitted an output")
        value = tensor.numpy().copy()
        comparison = metrics(arrays[name + "-output"], value)
        path = output / ("upstream-block00-" + name + "-output.f32")
        np.ascontiguousarray(value, dtype="<f4").tofile(path)
        result["outputs"][name] = {**comparison, "referenceFile": path.name, "bytes": path.stat().st_size}
    return result


def self_test():
    import numpy as np
    names = []
    def passed(name, condition):
        require(condition, "Self-test failed: " + name)
        names.append(name)
    def rejects(name, operation):
        try:
            operation()
        except ValueError:
            names.append(name)
            return
        raise AssertionError("Self-test did not reject: " + name)
    a = np.array([1, 2], dtype=np.float32)
    passed("identical-arrays", metrics(a, a)["bitwiseIdentical"])
    delta = metrics(a + 1, a)
    passed("known-error-magnitudes", delta["rmse"] == 1 and delta["maxAbsoluteError"] == 1
           and abs(delta["relativeL2"] - math.sqrt(2 / 5)) < 1e-12)
    passed("signed-zero-bitwise-distinction", not metrics(np.array([0.], dtype=np.float32), np.array([-0.], dtype=np.float32))["bitwiseIdentical"])
    rejects("shape-mismatch", lambda: metrics(a, a[:1]))
    rejects("actual-nan", lambda: metrics(np.array([np.nan, 2], dtype=np.float32), a))
    rejects("reference-infinity", lambda: metrics(a, np.array([np.inf, 2], dtype=np.float32)))
    rejects("empty-array", lambda: metrics(a[:0], a[:0]))
    patches = np.arange(6, dtype=np.float32).reshape(1, 3, 2)
    parts = list(split_patches(patches, [1, 2]))
    passed("patch-slicing-order", parts[0].tolist() == [[[0, 1]]] and parts[1].tolist() == [[[2, 3], [4, 5]]])
    rejects("patch-length-total", lambda: list(split_patches(patches, [1, 1])))
    rejects("zero-patch-length", lambda: list(split_patches(patches, [0, 3])))
    require("torch" not in sys.modules and "coremltools" not in sys.modules, "Array self-test imported a model framework")
    print(json.dumps({"status": "passed", "checks": names, "modelImportsOrPredictions": False}, indent=2))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--capture", type=Path)
    parser.add_argument("--output", type=Path)
    parser.add_argument("--source", type=Path, default=Path("build/Neodragon/upstream"))
    parser.add_argument("--weights", type=Path, default=Path(".model-cache/neodragon-source"))
    parser.add_argument("--fixture", type=Path, default=Path("LocalFramesTests/Fixtures/Cloud60Motion"))
    parser.add_argument("--aux-reference-report", type=Path, default=Path("build/QA-NineSecondQuality/Cloud60/MotionTrace3/report.json"))
    parser.add_argument("--validate-only", action="store_true")
    parser.add_argument("--self-test", action="store_true")
    args = parser.parse_args()
    if args.self_test:
        self_test()
        return 0
    if args.capture is None or args.output is None:
        parser.error("--capture and --output are required unless --self-test is used")
    if args.output.exists():
        parser.error("Use a new output directory; existing evidence is preserved")
    if any(args.output.resolve().is_relative_to(path.resolve())
           for path in (args.capture, args.fixture, args.source, args.weights)):
        parser.error("The output directory must be separate from immutable capture/source/weight inputs")
    started = time.monotonic()
    report = {"schemaVersion": 1, "status": "started", "sourceRevision": SOURCE_REVISION,
              "weightsRevision": WEIGHTS_REVISION, "scope": "Actual-input block0 numerical localization only; not a full-chain or quality assessment",
              "precisionInterpretation": "Upstream CLI defaults to BF16; the project 1% FP32 screen is descriptive, not an official precision/quality standard",
              "offline": True, "scriptSHA256": digest(Path(__file__)),
              "invocation": {"executable": sys.executable, "argv": sys.argv, "workingDirectory": str(Path.cwd())}}
    args.output.mkdir(parents=True)
    def save(phase):
        report["phase"] = phase
        report["elapsedSeconds"] = time.monotonic() - started
        (args.output / "report.json").write_text(json.dumps(report, indent=2, allow_nan=False) + "\n")
        print(phase, flush=True)
    try:
        save("validating-captured-inputs")
        captured, metadata, arrays, checksum = validate_capture(args.capture, args.fixture)
        report.update(captureReportSHA256=checksum, captureDirectory=str(args.capture.resolve()), firstBlockCapture=metadata,
                      capturedHead8ControlReproduced=captured["head8MatchesCapturedBitwise"])
        report["auxiliary"] = compare_auxiliary(arrays, args.aux_reference_report)
        if args.validate_only:
            report["status"] = "validated-capture-no-model-execution"
        else:
            save("verifying-pinned-source-and-local-weights")
            report["verifiedWeights"] = check_provenance(args.source, args.weights, True)
            save("running-only-upstream-block0")
            report["block0"] = run_reference(args.source, args.weights, arrays, args.output)
            report["status"] = "completed-block0-comparison"
    except Exception as error:
        report["status"] = "failed"
        report["error"] = f"{type(error).__name__}: {error}"
        traceback.print_exc()
    finally:
        report["processLifetimeMaxRSSBytes"] = resource.getrusage(resource.RUSAGE_SELF).ru_maxrss * (1 if sys.platform == "darwin" else 1024)
        save("completed" if report["status"] != "failed" else "failed")
    return 0 if report["status"] != "failed" else 1


if __name__ == "__main__":
    sys.exit(main())
