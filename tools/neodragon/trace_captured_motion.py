#!/usr/bin/env python3
"""Trace one captured late motion prediction using existing local model files.

Runs no generation or conversion. First reproduces the Cloud flow with local
Core ML head8, then observes the unmodified upstream Float32 forward block by
block if local reproduction agrees. Optional original24 and matched-input
probes are follow-ups; the latter call each original block directly.
The Float32 reference and 1% gate are project diagnostics, not a claim about
upstream default precision or the cause of perceived video artifacts.
"""
import argparse
import atexit
import gc
import hashlib
import importlib
import json
from pathlib import Path
import resource
import subprocess
import sys
import time
import types

from check_generated_trajectory import (
    SOURCE_REVISION, WEIGHTS_REVISION, check_provenance, compare, read_capture,
    read_json, read_tensor, require,
)
from fetch_weights import digest


def metrics(actual, reference):
    import numpy as np
    result = compare(actual, reference)
    result["bitwiseIdentical"] = bool(np.array_equal(
        np.ascontiguousarray(actual).view(np.uint32),
        np.ascontiguousarray(reference).view(np.uint32)))
    return result


def magnitude(value):
    import numpy as np
    require(bool(np.isfinite(value).all()), "Nonfinite trace tensor")
    return {"shape": list(value.shape), "minimum": float(value.min()),
            "maximum": float(value.max()), "rms": float(np.sqrt(np.mean(value.astype(np.float64) ** 2)))}


def component_report(directory, block=None, heads=None):
    report = read_json(directory / "report.json")
    require(report["status"] == "passed-component-parity"
            and report["sourceRevision"] == SOURCE_REVISION
            and report["weightsRevision"] == WEIGHTS_REVISION,
            f"Unvalidated conversion: {directory}")
    if block is not None:
        require(report["block"] == block and report["maximumSeconds"] == 9
                and report["precision"] == "mixed"
                and report.get("attentionHeadGroupSize", 24) == heads,
                f"Unexpected motion conversion: {directory}")


def trace(args, report, save):
    print("Loading offline diagnostic dependencies", flush=True)
    import coremltools as ct
    import numpy as np
    import torch
    from accelerate import init_empty_weights
    from safetensors import safe_open
    from reference_ssd_unet import streamed_weights

    torch.set_num_threads(4)
    torch.set_num_interop_threads(1)
    report.update(torch=torch.__version__, coremltools=ct.__version__,
                  torchThreads=4, torchInteropThreads=1,
                  coremlComputeUnits="CPU_ONLY; Core ML internal thread count is not explicitly capped")
    print("Validating captured tensors and pinned provenance", flush=True)
    manifest, latents, frames, motion, manifest_hash = read_capture(args.capture)
    del latents, frames
    require(manifest.get("historyPolicy") == "full-history-v1" and motion is not None,
            "A completed full-history motion capture is required")
    report["captureManifestSHA256"] = manifest_hash
    previous = read_json(args.reference_report)
    require(previous["captureManifestSHA256"] == manifest_hash
            and previous["sourceRevision"] == SOURCE_REVISION
            and previous["weightsRevision"] == WEIGHTS_REVISION,
            "Saved upstream reference belongs to another capture")
    saved_motion = previous["motion"]
    saved_reference = read_tensor(args.reference_report.parent, saved_motion["referenceFile"],
        saved_motion["shape"], [1, 16, 1, 40, 64], saved_motion["referenceFloat32SHA256"])
    report["savedReferenceReportSHA256"] = digest(args.reference_report)
    report["verifiedWeights"] = check_provenance(args.source, args.weights, True)
    component_report(args.aux)
    directories = {"head8": [args.head8 / f"block-{index:02}" for index in range(18)]}
    if args.original24:
        directories["original24"] = [args.base / f"dit-block{index}-9s-mixed-v1" for index in range(18)]
    for label, paths in directories.items():
        for index, directory in enumerate(paths):
            component_report(directory, index, 8 if label == "head8" else 24)
    report["models"] = {}
    cache = {}
    native = None
    native_directory = args.output / "native-bridge"
    if args.native_runner:
        require(args.native_runner.is_file(), "Missing native Core ML diagnostic runner")
        native_directory.mkdir()
        native = subprocess.Popen([str(args.native_runner.resolve())], stdin=subprocess.PIPE,
                                  stdout=subprocess.PIPE, text=True, bufsize=1)

        def close_native():
            if native.poll() is None:
                native.stdin.close()
                try:
                    native.wait(timeout=30)
                except subprocess.TimeoutExpired:
                    native.terminate()
                    native.wait(timeout=10)
        atexit.register(close_native)
        report["nativeRunner"] = {"path": str(args.native_runner.resolve()),
                                  "sha256": digest(args.native_runner),
                                  "processPID": native.pid,
                                  "resourceNote": "Parent peak RSS excludes the separate native prediction process"}

    def predict(key, package, inputs, retain=False):
        if key not in report["models"]:
            print("Preparing local model " + key, flush=True)
            files = []
            for path in sorted(package.rglob("*")):
                require(not path.is_symlink(), f"Model package symlink: {path}")
                if path.is_file():
                    files.append({"path": str(path.relative_to(package)), "bytes": path.stat().st_size,
                                  "sha256": digest(path)})
            require(bool(files), f"Missing model package: {package}")
            fingerprint = hashlib.sha256(json.dumps(files, sort_keys=True, separators=(",", ":")).encode()).hexdigest()
            report["models"][key] = {"path": str(package.resolve()), "fingerprint": fingerprint, "files": files}
        started = time.monotonic()
        if native is not None:
            payload = {}
            for name, value in inputs.items():
                file = native_directory / ("input-" + name + ".f32")
                np.ascontiguousarray(value, dtype="<f4").tofile(file)
                payload[name] = {"file": str(file.resolve()), "shape": list(value.shape)}
            request = {"package": str(package.resolve()), "inputs": payload,
                       "outputDirectory": str(native_directory.resolve()), "retain": retain}
            native.stdin.write(json.dumps(request) + "\n")
            native.stdin.flush()
            line = native.stdout.readline()
            require(bool(line), f"Native Core ML runner stopped (exit {native.poll()})")
            result = json.loads(line)
            require(result.get("status") == "ok", "Native Core ML error: " + result.get("error", "unknown"))
            owned = {}
            for name, item in result["outputs"].items():
                owned[name] = np.fromfile(item["file"], dtype="<f4").reshape(item["shape"])
                Path(item["file"]).unlink()
            for item in payload.values():
                Path(item["file"]).unlink()
            return owned, {"loadSeconds": result["loadSeconds"], "predictionSeconds": result["predictionSeconds"],
                           "bridgeWallSeconds": time.monotonic() - started}
        runtime = cache.get(key)
        if runtime is None:
            runtime = ct.models.MLModel(str(package), compute_units=ct.ComputeUnit.CPU_ONLY)
            if retain:
                cache[key] = runtime
        loaded = time.monotonic()
        prediction = runtime.predict({name: np.ascontiguousarray(value, dtype=np.float32)
                                      for name, value in inputs.items()})
        require(all(value.dtype == np.float32 for value in prediction.values()), "Unexpected Core ML output dtype")
        owned = {name: np.array(value, dtype=np.float32, copy=True) for name, value in prediction.items()}
        finished = time.monotonic()
        del prediction, runtime
        gc.collect()
        return owned, {"loadSeconds": loaded - started, "predictionSeconds": finished - loaded}

    package = types.ModuleType("neodragon_motion_trace_source")
    package.__path__ = [str(args.source / "neodragon")]
    sys.modules[package.__name__] = package
    source = importlib.import_module(package.__name__ + ".pyramid_mmdit")
    config = read_json(args.weights / "diffusion_transformer_320p/config.json")
    with init_empty_weights():
        model = source.PyramidMMDiT.from_config(config).float().eval()
    grids = [torch.from_numpy(value) for value in motion["grids"]]
    context = torch.from_numpy(motion["context"])
    pooled = torch.from_numpy(motion["pooled"])
    timestep = torch.tensor([motion["metadata"]["timestep"]], dtype=torch.float32)
    attention = torch.zeros((1, 128), dtype=torch.float32)
    attention[:, :motion["metadata"]["tokenCount"]] = 1
    report["inputs"] = {"unit": 27, "stage": 2, "timestep": float(timestep.item()),
                        "tokenCount": motion["metadata"]["tokenCount"], "context": magnitude(motion["context"]),
                        "pooled": magnitude(motion["pooled"]), "currentGrid": magnitude(motion["grids"][-1])}
    state_directory = args.output / "head8-states"
    state_directory.mkdir()
    report["phase"] = "preparing original geometry and auxiliary comparisons"
    save()
    checkpoint_path = args.weights / "diffusion_transformer_320p/diffusion_pytorch_model.safetensors"
    with safe_open(checkpoint_path, framework="pt", device="cpu") as checkpoint:
        restored = []
        for path, _ in list(model.named_buffers()):
            if path in checkpoint.keys():
                parent, name = path.rsplit(".", 1)
                value = checkpoint.get_tensor(path).float()
                model.get_submodule(parent)._buffers[name] = value
                restored.append({"name": path, "shape": list(value.shape), "dtype": str(value.dtype)})
        report["restoredCheckpointBuffers"] = restored
        with torch.inference_mode(), streamed_weights(model, checkpoint):
            original_time = model.time_text_embed(timestep, pooled).numpy().copy()
            merged = model.merge_input([grids], 128, attention)
        original_hidden = torch.cat(merged[0], dim=1).numpy().copy()
        mask = merged[-2][0].float().numpy()
        rope = merged[-1][0]
        cosine, sine = rope[..., 0, 0].numpy(), rope[..., 1, 0].numpy()
        report["geometry"] = {"imageTokens": merged[1][0], "maskShape": list(mask.shape),
            "maskSHA256": hashlib.sha256(mask.tobytes()).hexdigest(),
            "ropeCosSHA256": hashlib.sha256(cosine.tobytes()).hexdigest(),
            "ropeSinSHA256": hashlib.sha256(sine.tobytes()).hexdigest(),
            "method": "Unmodified upstream merge_input, Float32 mask and temporal RoPE"}
        time_result, _ = predict("aux/time_embedding", args.aux / "time_embedding.mlpackage",
                                {"timestep": timestep.numpy(), "pooled": motion["pooled"]}, True)
        local_time = time_result["time_embedding"]
        patches, patch_metrics, offset = [], [], 0
        for index, (grid, metadata) in enumerate(zip(motion["grids"], motion["metadata"]["grids"])):
            name = f"patch_s{metadata['scale']}_p2"
            result, _ = predict("aux/" + name, args.aux / (name + ".mlpackage"), {"latent": grid}, True)
            patch = result["hidden"]
            length = patch.shape[1]
            patch_metrics.append({"index": index, "scale": metadata["scale"],
                                  **metrics(patch, original_hidden[:, offset:offset + length])})
            patches.append(patch)
            offset += length
        local_initial = np.concatenate(patches, axis=1)
        report["auxiliary"] = {"timeEmbedding": metrics(local_time, original_time),
            "timeEmbeddingMagnitude": magnitude(local_time), "patches": patch_metrics,
            "combinedPatches": metrics(local_initial, original_hidden)}
        del original_hidden, patches
        report["chains"] = {}
        final_flows = {}
        for label, paths in directories.items():
            report["phase"] = "Core ML " + label
            report["chains"][label] = {"blocks": []}
            hidden, current_context = local_initial, motion["context"]
            for index, directory in enumerate(paths):
                name = f"transformer_block_{index:02}"
                print(f"Running local {label} block {index}", flush=True)
                prediction, timing = predict(label + "/" + name, directory / (name + ".mlpackage"),
                    {"hidden": hidden, "context": current_context, "time_embedding": local_time,
                     "attention_mask": mask, "rope_cos": cosine, "rope_sin": sine})
                item = {"index": index, **timing, "inputHidden": magnitude(hidden),
                        "inputContext": magnitude(current_context), "outputs": {}}
                for output_name, array in prediction.items():
                    if label == "head8":
                        np.save(state_directory / f"block-{index:02}-{output_name}.npy", array, allow_pickle=False)
                        item["outputs"][output_name] = magnitude(array)
                    else:
                        saved = np.load(state_directory / f"block-{index:02}-{output_name}.npy", allow_pickle=False)
                        item["outputs"][output_name] = {"versusHead8": metrics(array, saved)}
                hidden = prediction["hidden_out"]
                if index < 17:
                    current_context = prediction["context_out"]
                report["chains"][label]["blocks"].append(item)
                save()
            prediction, _ = predict("aux/output_s2", args.aux / "output_s2.mlpackage",
                {"hidden": hidden[:, -640:], "time_embedding": local_time}, True)
            flow = prediction["predicted_flow"]
            final_flows[label] = flow
            flow.astype("<f4").tofile(args.output / (label + "-flow.f32"))
            report["chains"][label]["versusCloud"] = metrics(flow, motion["flow"])
            report["chains"][label]["versusSavedUpstreamFloat32"] = metrics(flow, saved_reference)
            print(f"{label} versus Cloud: relative L2 {report['chains'][label]['versusCloud']['relativeL2']:.9g}; "
                  f"bitwise identical {report['chains'][label]['versusCloud']['bitwiseIdentical']}", flush=True)
            save()
            if label == "head8" and report["chains"][label]["versusCloud"]["relativeL2"] > 1e-5:
                report["status"] = "local-cloud-reproduction-mismatch"
                report["phase"] = "stopped before upstream block trace"
                report["interpretation"] = "Cross-runtime mismatch; this alone does not establish source corruption or a conversion defect."
                save()
                return
        if args.original24:
            report["head8VersusOriginal24"] = metrics(final_flows["head8"], final_flows["original24"])
        report["sourceTrace"] = []
        report["phase"] = "unmodified upstream forward and matched-input block probes"
        save()

        def observe(index, block, outputs):
            actual = {"hidden_out": np.load(state_directory / f"block-{index:02}-hidden_out.npy", allow_pickle=False)}
            references = {"hidden_out": outputs[1].numpy()}
            if index < 17:
                actual["context_out"] = np.load(state_directory / f"block-{index:02}-context_out.npy", allow_pickle=False)
                references["context_out"] = outputs[0].numpy()
            item = {"index": index,
                    "cumulative": {name: metrics(actual[name], reference) for name, reference in references.items()}}
            if args.matched_input:
                before_hidden = local_initial if index == 0 else np.load(state_directory / f"block-{index - 1:02}-hidden_out.npy", allow_pickle=False)
                before_context = motion["context"] if index == 0 else np.load(state_directory / f"block-{index - 1:02}-context_out.npy", allow_pickle=False)
                # Direct forward bypasses this block's observation hook, while
                # parameter-loading leaf hooks still execute. No arithmetic rewrite.
                matched_context, matched_hidden = block.forward(hidden_states=torch.from_numpy(before_hidden),
                    encoder_hidden_states=torch.from_numpy(before_context), encoder_attention_mask=attention,
                    temb=torch.from_numpy(local_time), attention_mask=merged[-2], hidden_length=merged[1],
                    image_rotary_emb=merged[-1])
                matched = {"hidden_out": matched_hidden.numpy()}
                if matched_context is not None:
                    matched["context_out"] = matched_context.numpy()
                item["matchedInput"] = {name: metrics(actual[name], reference) for name, reference in matched.items()}
            report["sourceTrace"].append(item)
            print(f"Block {index}: cumulative hidden L2 {item['cumulative']['hidden_out']['relativeL2']:.9g}" +
                  (f"; matched-input hidden L2 {item['matchedInput']['hidden_out']['relativeL2']:.9g}" if args.matched_input else ""), flush=True)
            save()

        hooks = [block.register_forward_hook(lambda block, inputs, outputs, index=index: observe(index, block, outputs))
                 for index, block in enumerate(model.transformer_blocks)]
        try:
            with torch.inference_mode(), streamed_weights(model, checkpoint):
                expected = model(sample=[grids], encoder_hidden_states=context, encoder_attention_mask=attention,
                                 pooled_projections=pooled, timestep_ratio=timestep)[0].numpy().copy()
                require([item["index"] for item in report["sourceTrace"]] == list(range(18)), "Incomplete source block trace")
                if args.matched_input:
                    last_hidden = np.load(state_directory / "block-17-hidden_out.npy", allow_pickle=False)
                    projected = model.proj_out(model.norm_out(torch.from_numpy(last_hidden),
                                              torch.from_numpy(local_time), hidden_length=merged[1]))
                    matched_head = model.split_output(projected, merged[1], merged[2], merged[3], merged[4], merged[5])[0].numpy()
                    report["outputHeadMatchedInput"] = metrics(final_flows["head8"], matched_head)
        finally:
            for hook in hooks:
                hook.remove()
        report["sourceReplayVersusSavedReference"] = metrics(expected, saved_reference)
        expected.astype("<f4").tofile(args.output / "traced-upstream-flow.f32")
        require(report["sourceReplayVersusSavedReference"]["relativeL2"] <= 1e-5,
                "Observed source forward did not reproduce the saved upstream reference")
        for kind in (["cumulative", "matchedInput"] if args.matched_input else ["cumulative"]):
            report["firstBlockOutsideOnePercent_" + kind] = next(
                (item["index"] for item in report["sourceTrace"] if any(
                    not output["withinThreshold"] for output in item[kind].values())), None)
        report["status"] = "completed-motion-trace"
        report["phase"] = "completed"
        save()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--capture", type=Path, required=True)
    parser.add_argument("--reference-report", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--source", type=Path, default=Path("build/Neodragon/upstream"))
    parser.add_argument("--weights", type=Path, default=Path(".model-cache/neodragon-source"))
    parser.add_argument("--base", type=Path, default=Path("build/Neodragon"))
    parser.add_argument("--head8", type=Path, default=Path("build/NeodragonMemoryQuality/head8-v1"))
    parser.add_argument("--aux", type=Path, default=Path("build/Neodragon/dit-aux-mixed-v1"))
    parser.add_argument("--original24", action="store_true", help="Also compare the existing original 24-head Core ML chain")
    parser.add_argument("--matched-input", action="store_true", help="Also isolate each block using matched-input upstream probes")
    parser.add_argument("--native-runner", type=Path, help="Compiled trace_coreml_predict.swift helper; bypass the Python Core ML bridge")
    args = parser.parse_args()
    if args.output.exists():
        parser.error("Use a new output directory")
    if any(args.output.resolve().is_relative_to(path.resolve()) for path in (args.capture, args.source, args.weights, args.head8, args.aux)):
        parser.error("Output must be outside immutable input directories")
    args.output.mkdir(parents=True)
    started = time.monotonic()
    report = {"schemaVersion": 1, "status": "started", "sourceRevision": SOURCE_REVISION,
              "weightsRevision": WEIGHTS_REVISION,
              "original24Enabled": args.original24, "matchedInputProbesEnabled": args.matched_input,
              "scope": "Actual-input numerical trace. Project Float32 reference and 1% gate; no perceptual quality conclusion or conversion changes."}

    def save():
        report["elapsedSeconds"] = time.monotonic() - started
        report["processLifetimeMaxRSS"] = resource.getrusage(resource.RUSAGE_SELF).ru_maxrss
        report["maxRSSUnit"] = "bytes" if sys.platform == "darwin" else "KiB"
        temporary = args.output / "report.json.tmp"
        temporary.write_text(json.dumps(report, indent=2, allow_nan=False) + "\n")
        temporary.replace(args.output / "report.json")

    try:
        trace(args, report, save)
    except Exception as error:
        import traceback
        traceback.print_exc()
        report["status"] = "failed"
        report["error"] = f"{type(error).__name__}: {error}"
    finally:
        save()
        print(f"{report['status']}: {args.output / 'report.json'}", flush=True)
    return 0 if report["status"] == "completed-motion-trace" else 1


if __name__ == "__main__":
    sys.exit(main())
