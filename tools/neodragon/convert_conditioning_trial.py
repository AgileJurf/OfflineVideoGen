#!/usr/bin/env python3
"""Export an isolated FP32 image encoder for the captured Cloud62 anchors.

Uses only pinned local sources/weights and existing T=1 specialization. Checks
all four real inputs against the original encoder before export. This does not
execute Core ML, generate video, modify the installed model, or establish quality.
"""
import argparse
import gc
import importlib
import json
import os
from pathlib import Path
import platform
import resource
import shutil
import sys
import time
import traceback

for _name in ("OMP_NUM_THREADS", "MKL_NUM_THREADS", "OPENBLAS_NUM_THREADS",
              "VECLIB_MAXIMUM_THREADS", "NUMEXPR_NUM_THREADS"):
    os.environ[_name] = "4"
os.environ["HF_HUB_OFFLINE"] = "1"
os.environ["TRANSFORMERS_OFFLINE"] = "1"
os.environ["HF_HUB_DISABLE_TELEMETRY"] = "1"

from check_generated_trajectory import (SOURCE_REVISION, WEIGHTS_REVISION,
    captured_path, check_hash, check_provenance, compare, digest, read_json,
    read_tensor, require)

EXPERIMENT_ID = "neodragon-image-encoder-2d-fp32-cloud62-trial-v1"
CAPTURE_SHA256 = "3ab753f6d7288ed718bae2e56bd1507cf55e75a9d3f24a752899d0e9ecf38f82"
CAPTURE_COMMIT = "73254a1e8b3440152c44802713772c0dcaf80386"
SPECIALIZATION_LIMIT = 1e-5


def write_json(path, value):
    temporary = path.with_name(path.name + ".tmp")
    temporary.write_text(json.dumps(value, indent=2, allow_nan=False) + "\n")
    temporary.replace(path)


def file_record(path, relative_to):
    require(path.is_file() and not path.is_symlink(), f"Invalid artifact: {path}")
    return {"path": str(path.relative_to(relative_to)), "bytes": path.stat().st_size,
            "sha256": digest(path)}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source", type=Path, default=Path("build/Neodragon/upstream"))
    parser.add_argument("--weights", type=Path, default=Path(".model-cache/neodragon-source"))
    parser.add_argument("--capture", type=Path, required=True)
    parser.add_argument("--baseline-index", type=Path,
                        default=Path("build/Neodragon/native-runtime-9s-v1/package-index.json"))
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    if args.output.exists():
        parser.error("Use a new output directory; existing trial evidence is preserved")
    args.output.mkdir(parents=True)
    started = time.monotonic()
    report = {"schemaVersion": 1, "status": "started", "experimentID": EXPERIMENT_ID,
              "scope": "Actual-input specialization parity and FP32 export only; Core ML runtime and visual quality untested",
              "sourceRevision": SOURCE_REVISION, "weightsRevision": WEIGHTS_REVISION,
              "precision": "float32", "threads": 4, "singleFrame2DSpecialization": True,
              "host": platform.platform(), "cases": [], "deviceValidated": False,
              "specializationRelativeL2Limit": SPECIALIZATION_LIMIT}

    def checkpoint(phase):
        report["phase"] = phase
        report["elapsedSeconds"] = time.monotonic() - started
        write_json(args.output / "report.json", report)
        event = {"phase": phase, "elapsedSeconds": report["elapsedSeconds"]}
        with (args.output / "events.jsonl").open("a") as stream:
            stream.write(json.dumps(event) + "\n")
        print(json.dumps(event), flush=True)

    try:
        write_json(args.output / "invocation.json", {
            "executable": sys.executable, "argv": sys.argv, "workingDirectory": str(Path.cwd()),
            "pid": os.getpid(), "scriptSHA256": digest(Path(__file__)),
            "offline": True, "threads": 4})
        checkpoint("verifying-local-provenance")
        report["verifiedWeights"] = check_provenance(args.source, args.weights, False)
        manifest_path = captured_path(args.capture, "manifest.json")
        check_hash(manifest_path, CAPTURE_SHA256)
        manifest = read_json(manifest_path)
        require(manifest.get("schemaVersion") == 1 and manifest.get("status") == "completed",
                "Cloud62 capture is incomplete")
        policy = manifest["policy"]
        require(policy["appCommit"] == CAPTURE_COMMIT
                and policy["sourceRevision"] == SOURCE_REVISION
                and policy["weightsRevision"] == WEIGHTS_REVISION
                and policy["durationSeconds"] == "9", "Unexpected capture provenance")
        report["captureManifestSHA256"] = CAPTURE_SHA256
        report["captureAppCommit"] = CAPTURE_COMMIT
        baseline = read_json(args.baseline_index)
        baseline_model = next(item for item in baseline["models"] if item["name"] == "image_encoder")
        for item in baseline_model["files"]:
            path = captured_path(Path(baseline_model["packagePath"]), item["path"])
            require(path.stat().st_size == item["bytes"], "Baseline package byte count changed")
            check_hash(path, item["sha256"])
        report["originalEncoder"] = baseline_model
        report["baselineIndexSHA256"] = digest(args.baseline_index)
        checkpoint("importing-conversion-libraries")
        import coremltools as ct
        import numpy as np
        import torch
        from accelerate import init_empty_weights
        from safetensors import safe_open
        from convert_image_encoder import ImageEncoder, specialize_first_frame
        from convert_transformer_block import source_modules
        torch.set_num_threads(4)
        torch.set_num_interop_threads(1)
        report["torch"] = torch.__version__
        report["coremltools"] = ct.__version__
        report["numpy"] = np.__version__

        def metrics(actual, reference):
            normalized_actual = (actual[:, :16] - np.float32(.1490)) * np.float32(.5430)
            normalized_reference = (reference[:, :16] - np.float32(.1490)) * np.float32(.5430)
            return {"moments": compare(actual, reference),
                    "mean": compare(actual[:, :16], reference[:, :16]),
                    "normalizedMean": compare(normalized_actual, normalized_reference),
                    "logVariance": compare(actual[:, 16:], reference[:, 16:])}

        def save_array(name, array):
            path = args.output / name
            np.ascontiguousarray(array, dtype="<f4").tofile(path)
            return {**file_record(path, args.output), "shape": list(array.shape),
                    "format": "little-endian-float32-contiguous-NCTHW"}

        inputs, captured, original = [], [], []
        for segment in range(1, 5):
            stem = "conditioning" if segment == 1 else f"segment-{segment}-conditioning"
            records = [manifest["files"][stem + suffix] for suffix in ("-input.f32", "-moments.f32")]
            image = read_tensor(args.capture, records[0]["path"], records[0]["shape"],
                                [1, 3, 1, 320, 512], records[0]["sha256"])
            moments = read_tensor(args.capture, records[1]["path"], records[1]["shape"],
                                  [1, 32, 1, 40, 64], records[1]["sha256"])
            inputs.append(torch.from_numpy(image))
            captured.append(moments)
            report["cases"].append({"segment": segment, "captureInput": records[0],
                                    "captureMoments": records[1]})
        checkpoint("loading-original-encoder")
        source_modules(args.source)
        module = importlib.import_module("neodragon_source.asymmetric_causal_video_vae")
        config = read_json(args.weights / "causal_video_vae/config.json")
        with init_empty_weights():
            encoder = module.CausalVaeEncoder(**{key.removeprefix("encoder_"): value
                for key, value in config.items() if key.startswith("encoder_")}).float().eval()
            quant = module.CausalConv3d(32, 32, kernel_size=1, stride=1).float().eval()
        with safe_open(args.weights / "causal_video_vae/diffusion_pytorch_model.safetensors",
                       framework="pt", device="cpu") as weights:
            for target, prefix in [(encoder, "encoder."), (quant, "quant_conv.")]:
                state = {key.removeprefix(prefix): weights.get_tensor(key).float()
                         for key in weights.keys() if key.startswith(prefix)}
                require(set(state) == set(target.state_dict()), "Encoder weight keys differ")
                target.load_state_dict(state, strict=True, assign=True)
                del state
        model = ImageEncoder(encoder, quant).float().eval().requires_grad_(False)
        report["originalParameterCount"] = sum(p.numel() for p in model.parameters())
        with torch.inference_mode():
            for index, image in enumerate(inputs):
                checkpoint(f"original-reference-segment-{index + 1}")
                value = model(image).numpy().copy()
                require(value.shape == (1, 32, 1, 40, 64) and bool(np.isfinite(value).all()),
                        "Original encoder output is invalid")
                original.append(value)
                item = report["cases"][index]
                item["originalMoments"] = save_array(f"segment-{index + 1}-original-moments.f32", value)
                item["originalNormalizedMean"] = save_array(f"segment-{index + 1}-original-normalized-mean.f32",
                    (value[:, :16] - np.float32(.1490)) * np.float32(.5430))
                item["cloudMixedVsOriginal"] = metrics(captured[index], value)
            checkpoint("specializing-existing-single-frame-graph")
            report["specializedCausalConvolutions"] = sum(isinstance(m, module.CausalConv3d) for m in model.modules())
            specialize_first_frame(model, module.CausalConv3d)
            require(report["specializedCausalConvolutions"] > 0
                    and not any(isinstance(m, module.CausalConv3d) for m in model.modules()),
                    "Single-frame specialization was incomplete")
            report["specializedParameterCount"] = sum(p.numel() for p in model.parameters())
            gc.collect()
            specialized = []
            for index, image in enumerate(inputs):
                checkpoint(f"specialization-check-segment-{index + 1}")
                value = model(image).numpy().copy()
                specialized.append(value)
                item = report["cases"][index]
                item["specializedMoments"] = save_array(f"segment-{index + 1}-specialized-moments.f32", value)
                item["specializedVsOriginal"] = metrics(value, original[index])
                require(all(m["relativeL2"] <= SPECIALIZATION_LIMIT
                            for m in item["specializedVsOriginal"].values()),
                        "T=1 specialization differs from the original on an actual captured input")
            checkpoint("tracing-float32-specialization")
            traced = torch.jit.trace(model, (inputs[0],), strict=True, check_trace=False)
            for index, image in enumerate(inputs):
                value = traced(image).numpy().copy()
                parity = metrics(value, specialized[index])
                report["cases"][index]["traceVsSpecialized"] = parity
                require(all(m["relativeL2"] <= SPECIALIZATION_LIMIT for m in parity.values()),
                        "Traced graph differs on an actual captured input")
        checkpoint("converting-float32-without-runtime-load")
        converted = ct.convert(traced, convert_to="mlprogram", minimum_deployment_target=ct.target.iOS18,
            compute_precision=ct.precision.FLOAT32, skip_model_load=True,
            inputs=[ct.TensorType(name="image", shape=(1, 3, 1, 320, 512), dtype=np.float32)],
            outputs=[ct.TensorType(name="moments", dtype=np.float32)])
        converted.short_description = "Isolated FP32 single-frame Neodragon encoder experiment; runtime and quality validation pending"
        converted.user_defined_metadata.update({"experimentID": EXPERIMENT_ID,
            "sourceRevision": SOURCE_REVISION, "weightsRevision": WEIGHTS_REVISION,
            "captureManifestSHA256": CAPTURE_SHA256, "computePrecision": "float32"})
        package = args.output / "image_encoder.mlpackage"
        converted.save(str(package))
        del model, encoder, quant, traced, converted
        gc.collect()
        checkpoint("indexing-export-and-license-provenance")
        notices = []
        for source_path, destination in [
            (args.source / "LICENSE.txt", "LICENSE.txt"),
            (Path(__file__).with_name("THIRD-PARTY-NOTICES.txt"), "THIRD-PARTY-NOTICES.txt"),
            (Path(__file__).with_name("source-lock.json"), "source-lock.json")]:
            target = args.output / destination
            shutil.copyfile(source_path, target)
            notices.append({**file_record(target, args.output), "copiedFrom": str(source_path.resolve())})
        package_files = [file_record(p, package) for p in sorted(package.rglob("*")) if p.is_file()]
        require(package_files and not any(p.is_symlink() for p in package.rglob("*")), "Invalid exported package")
        import hashlib
        fingerprint = hashlib.sha256(json.dumps(package_files, sort_keys=True, separators=(",", ":")).encode()).hexdigest()
        index = {"schemaVersion": 1, "experimentID": EXPERIMENT_ID,
            "sourceRevision": SOURCE_REVISION, "weightsRevision": WEIGHTS_REVISION,
            "captureManifestSHA256": CAPTURE_SHA256, "precision": "float32",
            "runtimeValidated": False, "qualityValidated": False,
            "model": {"name": "image_encoder", "packagePath": package.name,
                      "bytes": sum(p["bytes"] for p in package_files),
                      "fingerprint": fingerprint, "files": package_files},
            "licenseProvenance": notices}
        write_json(args.output / "package-index.json", index)
        index_sha = digest(args.output / "package-index.json")
        (args.output / "package-index.sha256").write_text(index_sha + "  package-index.json\n")
        report["package"] = index["model"]
        report["packageIndexSHA256"] = index_sha
        report["licenseProvenance"] = notices
        report["status"] = "exported-actual-input-specialization-passed-runtime-untested"
        checkpoint("completed")
    except BaseException as error:
        report["status"] = "failed"
        report["error"] = f"{type(error).__name__}: {error}"
        traceback.print_exc()
        checkpoint("failed")
    finally:
        report["elapsedSeconds"] = time.monotonic() - started
        report["processLifetimeMaxRSSBytes"] = resource.getrusage(resource.RUSAGE_SELF).ru_maxrss
        write_json(args.output / "report.json", report)
        print(json.dumps({k: report[k] for k in ("status", "phase", "elapsedSeconds", "processLifetimeMaxRSSBytes")}), flush=True)
    return 0 if report["status"] == "exported-actual-input-specialization-passed-runtime-untested" else 1


if __name__ == "__main__":
    sys.exit(main())
