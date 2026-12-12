#!/usr/bin/env python3
"""Compare a captured nine-second trajectory with pinned, local PyTorch models.

No downloads, Core ML execution, generation, or capture edits occur. The decoder
uses the upstream sequential traversal and Float32 weights; only selected RGB
frames are compared and exported as PNGs. --motion additionally compares the
captured unit 27 / stage 2 flow with the complete upstream transformer.

Example (use an existing complete capture and a new output directory):
  python tools/neodragon/check_generated_trajectory.py --capture CAPTURE \
      --output NEW_OUTPUT --motion

Numerical parity does not establish perceived quality or full-pipeline parity.
"""
import argparse
import gc
import hashlib
import importlib
import importlib.util
import json
import math
import os
from pathlib import Path, PurePosixPath
import re
import resource
import sys
import time
import types

# Set these before importing numerical/Hugging Face libraries. All models below
# are constructed from verified local configuration and safetensors files.
for _name in ("OMP_NUM_THREADS", "MKL_NUM_THREADS", "OPENBLAS_NUM_THREADS",
              "VECLIB_MAXIMUM_THREADS", "NUMEXPR_NUM_THREADS"):
    os.environ[_name] = "4"
os.environ["HF_HUB_OFFLINE"] = "1"
os.environ["TRANSFORMERS_OFFLINE"] = "1"
os.environ["HF_HUB_DISABLE_TELEMETRY"] = "1"

from fetch_weights import digest, verify

SOURCE_REVISION = "d2abbe99f46577c4e1db682ad3c26832ec0c23b9"
WEIGHTS_REVISION = "5bdc87a4895a4fd148ca14c03181345d278d1040"
LATENT_SHAPE = [1, 16, 28, 40, 64]
FRAME_SHAPE = [1, 3, 1, 320, 512]
FRAME_INDICES = [0, 24, 48, 72, 96, 120, 144, 168, 192, 215]
RELATIVE_L2_LIMIT = 0.01


def require(condition, message):
    if not condition:
        raise ValueError(message)


def read_json(path):
    require(path.is_file() and path.stat().st_size <= 1_048_576,
            f"Missing or oversized JSON: {path}")

    def unique_pairs(pairs):
        result = {}
        for key, value in pairs:
            require(key not in result, f"Duplicate JSON key {key!r}: {path}")
            result[key] = value
        return result

    def invalid_constant(value):
        raise ValueError(f"Nonfinite JSON value {value}: {path}")

    result = json.loads(path.read_text(), object_pairs_hook=unique_pairs,
                        parse_constant=invalid_constant)
    require(isinstance(result, dict), f"Expected a JSON object: {path}")
    return result


def captured_path(directory, name):
    require(isinstance(name, str) and name != "", "Missing capture filename")
    relative = PurePosixPath(name)
    require(not relative.is_absolute() and ".." not in relative.parts
            and str(relative) == name and "\\" not in name,
            f"Unsafe capture filename: {name}")
    path = directory
    for part in relative.parts:
        path = path / part
        require(not path.is_symlink(), f"Capture symlink is not allowed: {name}")
    require(path.is_file() and path.resolve().is_relative_to(directory.resolve()),
            f"Missing or escaped capture file: {name}")
    return path


def check_hash(path, expected):
    require(isinstance(expected, str) and re.fullmatch(r"[0-9a-f]{64}", expected),
            f"Missing or invalid SHA-256: {path.name}")
    require(digest(path) == expected, f"SHA-256 mismatch: {path.name}")


def check_shape(actual, expected, label):
    require(isinstance(actual, list) and all(type(n) is int for n in actual)
            and actual == expected, f"Invalid shape for {label}: expected {expected}")


def read_tensor(directory, name, shape, expected_shape, checksum):
    check_shape(shape, expected_shape, name)
    path = captured_path(directory, name)
    require(path.stat().st_size == math.prod(shape) * 4, f"Byte count mismatch: {name}")
    require(isinstance(checksum, str) and re.fullmatch(r"[0-9a-f]{64}", checksum),
            f"Missing or invalid SHA-256: {name}")
    data = path.read_bytes()
    require(hashlib.sha256(data).hexdigest() == checksum, f"SHA-256 mismatch: {name}")
    # Decode the declared little-endian format even on a host with another byte
    # order. Copying makes each tensor independent of its immutable input file.
    import numpy as np
    value = np.frombuffer(data, dtype="<f4").astype(np.float32, copy=True).reshape(shape)
    require(bool(np.isfinite(value).all()), f"Nonfinite captured tensor: {name}")
    return value


def read_capture(directory):
    require(directory.is_dir(), "The capture directory does not exist")
    manifest_path = captured_path(directory, "manifest.json")
    manifest = read_json(manifest_path)
    require(type(manifest.get("schemaVersion")) is int and manifest["schemaVersion"] == 1,
            "Unsupported capture schemaVersion")
    require(manifest.get("status") == "completed", "Capture is not completed")
    require(manifest.get("format") == "little-endian-float32-contiguous",
            "Capture does not declare contiguous little-endian Float32 tensors")
    require(manifest.get("sourceRevision") == SOURCE_REVISION
            and manifest.get("weightsRevision") == WEIGHTS_REVISION,
            "Capture does not identify the pinned source and weights")
    latents = read_tensor(directory, "normalized-latents.bin", manifest.get("latentShape"),
                          LATENT_SHAPE, manifest.get("normalizedLatentsSHA256"))
    selected = manifest.get("selectedFrames")
    require(isinstance(selected, list) and len(selected) == len(FRAME_INDICES)
            and all(isinstance(item, dict) for item in selected),
            "Capture must contain the ten selected frames")
    indices = [item.get("index") for item in selected]
    require(all(type(index) is int for index in indices) and indices == FRAME_INDICES,
            "Selected frame indices are missing, duplicated, or out of order")
    frames = {}
    for item in selected:
        frames[item["index"]] = read_tensor(directory, item.get("file"), item.get("shape"),
                                            FRAME_SHAPE, item.get("sha256"))
    motion = None
    has_motion = (directory / "motion-stage.json").exists()
    require(has_motion == ("motionStageSHA256" in manifest),
            "Motion capture JSON must be bound by manifest.motionStageSHA256")
    if has_motion:
        path = captured_path(directory, "motion-stage.json")
        check_hash(path, manifest["motionStageSHA256"])
        metadata = read_json(path)
        require(type(metadata.get("unit")) is int and metadata["unit"] == 27
                and type(metadata.get("stage")) is int and metadata["stage"] == 2,
                "Motion capture must be unit 27, stage 2")
        require(type(metadata.get("tokenCount")) is int
                and 1 <= metadata["tokenCount"] <= 128, "Invalid motion tokenCount")
        require(type(metadata.get("timestep")) in (int, float)
                and metadata["timestep"] == 386, "Invalid stage-2 timestep")
        grids = metadata.get("grids")
        scales = [0] * 25 + [1, 2, 2]
        require(isinstance(grids, list) and len(grids) == len(scales)
                and all(isinstance(item, dict) for item in grids),
                "Motion capture must contain all 28 ordered latent grids")
        values = []
        for item, scale in zip(grids, scales):
            require(type(item.get("scale")) is int and item["scale"] == scale,
                    "Motion history pyramid scales do not match upstream")
            height, width = [(10, 16), (20, 32), (40, 64)][scale]
            values.append(read_tensor(directory, item.get("file"), item.get("shape"),
                                       [1, 16, 1, height, width], item.get("sha256")))
        motion = {"metadata": metadata, "grids": values}
        for name, shape in [("context", [1, 128, 1536]), ("pooled", [1, 2048]),
                            ("flow", [1, 16, 1, 40, 64])]:
            motion[name] = read_tensor(directory, metadata.get(name + "File"),
                                       metadata.get(name + "Shape"), shape,
                                       metadata.get(name + "SHA256"))
    return manifest, latents, frames, motion, digest(manifest_path)


def check_provenance(source, weights, include_motion):
    lock = read_json(Path(__file__).with_name("source-lock.json"))
    require(lock["sourceRevision"] == SOURCE_REVISION
            and lock["weightsRevision"] == WEIGHTS_REVISION, "Unexpected source lock revisions")
    for entry in lock["sourceFiles"]:
        path = source / entry["path"]
        require(path.is_file() and digest(path) == entry["sha256"],
                "Unverified pinned source: " + entry["path"])
    components = {"causal_video_vae"}
    if include_motion:
        components.add("diffusion_transformer_320p")
    checked = []
    for entry in lock["files"]:
        if entry["path"].split("/")[0] in components:
            require(verify(weights / entry["path"], entry),
                    "Missing or unverified local weights/config: " + entry["path"])
            checked.append({key: entry[key] for key in ("path", "bytes", "sha256")})
    return checked


def compare(actual, reference):
    import numpy as np
    require(actual.shape == reference.shape, "Reference output shape mismatch")
    require(bool(np.isfinite(actual).all() and np.isfinite(reference).all()),
            "Nonfinite comparison tensor")
    delta = actual.astype(np.float64) - reference.astype(np.float64)
    relative = float(np.linalg.norm(delta) / max(np.linalg.norm(reference.astype(np.float64)), 1e-30))
    return {"shape": list(reference.shape), "relativeL2": relative,
            "rmse": float(np.sqrt(np.mean(delta ** 2))),
            "maxAbsoluteError": float(np.abs(delta).max()),
            "withinThreshold": relative <= RELATIVE_L2_LIMIT,
            "referenceFloat32SHA256": hashlib.sha256(np.ascontiguousarray(reference, dtype="<f4").tobytes()).hexdigest()}


def save_png(array, path):
    import numpy as np
    from PIL import Image
    rgb = array[0, :, 0].transpose(1, 2, 0)
    # Match upstream's Float32 [-1, 1] to uint8 mapping. Metrics use the original
    # float tensors, before clipping, quantization, or image encoding.
    pixels = np.clip(rgb * np.float32(127.5) + np.float32(127.5), 0, 255).astype(np.uint8)
    Image.fromarray(pixels, mode="RGB").save(path)


def check_decoder(source, weights, latents, captured_frames, output):
    from accelerate import init_empty_weights
    from safetensors import safe_open
    import numpy as np
    import torch
    from reference_ssd_unet import streamed_weights

    path = source / "neodragon/asymmetric_causal_video_vae/decoder.py"
    spec = importlib.util.spec_from_file_location("neodragon_trajectory_decoder", path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    config = read_json(weights / "causal_video_vae/config.json")
    with init_empty_weights():
        decoder = module.TAEHVDecoder(image_channels=config["encoder_in_channels"],
            latent_channels=config["encoder_out_channels"], n_f=config["decoder_num_features"],
            decoder_time_upscale=config["decoder_time_upscale"],
            decoder_space_upscale=config["decoder_space_upscale"]).float().eval()
    require(decoder.frames_to_trim == 7, "Unexpected decoder warm-up geometry")
    physical = latents.copy()
    physical[:, :, :1] = physical[:, :, :1] / np.float32(0.5430) + np.float32(0.1490)
    physical[:, :, 1:] = physical[:, :, 1:] / np.float32(0.3031) + np.float32(-0.2343)
    require(bool(np.isfinite(physical).all()), "Latent denormalization produced nonfinite values")
    started = time.monotonic()
    with safe_open(weights / "causal_video_vae/diffusion_pytorch_model.safetensors", framework="pt", device="cpu") as checkpoint:
        require({key.removeprefix("decoder.") for key in checkpoint.keys() if key.startswith("decoder.")}
                == set(decoder.state_dict()), "Decoder checkpoint parameters do not match the source")
        post = torch.nn.Conv2d(16, 16, 1).float().eval()
        post.load_state_dict({"weight": checkpoint.get_tensor("post_quant_conv.conv.weight").float().squeeze(2),
                              "bias": checkpoint.get_tensor("post_quant_conv.conv.bias").float()}, strict=True)
        prefixed = types.SimpleNamespace(get_tensor=lambda key: checkpoint.get_tensor("decoder." + key))
        with torch.inference_mode(), streamed_weights(decoder, prefixed):
            # The upstream sequential traversal retains exact per-block history
            # and avoids materializing high-channel activations for 224 frames.
            # Post-quantization is the original pointwise convolution, evaluated
            # as 2D because its temporal kernel and stride are both one.
            quantized = post(torch.from_numpy(physical)[0].permute(1, 0, 2, 3))[None]
            frames = module.apply_model_with_memblocks(decoder.blocks, quantized,
                                                       parallel=False, show_progress_bar=False)
    require(list(frames.shape) == [1, 224, 3, 320, 512], "Invalid upstream decoder shape")
    require(bool(torch.isfinite(frames).all()), "Nonfinite upstream decoder output")
    results = []
    for index, captured in captured_frames.items():
        reference = frames[:, index + decoder.frames_to_trim:index + decoder.frames_to_trim + 1]
        reference = reference.permute(0, 2, 1, 3, 4).numpy()
        item = {"index": index, **compare(captured, reference)}
        for label, array in [("reference", reference), ("captured", captured)]:
            filename = f"{label}-frame-{index:03}.png"
            save_png(array, output / filename)
            item[label + "PNG"] = {"file": filename, "sha256": digest(output / filename)}
        results.append(item)
        print(f"Decoder frame {index}: relative L2 {item['relativeL2']:.8g}", flush=True)
    return {"reference": "Pinned upstream apply_model_with_memblocks(parallel=False), Float32 CPU",
            "nativeFrames": 217, "selectedFrames": results, "seconds": time.monotonic() - started,
            "withinThreshold": all(item["withinThreshold"] for item in results)}


def check_motion(source, weights, motion, output):
    from accelerate import init_empty_weights
    from safetensors import safe_open
    import torch
    from reference_ssd_unet import streamed_weights

    package = types.ModuleType("neodragon_trajectory_source")
    package.__path__ = [str(source / "neodragon")]
    sys.modules[package.__name__] = package
    module = importlib.import_module(package.__name__ + ".pyramid_mmdit")
    config = read_json(weights / "diffusion_transformer_320p/config.json")
    with init_empty_weights():
        model = module.PyramidMMDiT.from_config(config).float().eval()
    mask = torch.zeros((1, 128), dtype=torch.float32)
    mask[:, :motion["metadata"]["tokenCount"]] = 1
    started = time.monotonic()
    with safe_open(weights / "diffusion_transformer_320p/diffusion_pytorch_model.safetensors", framework="pt", device="cpu") as checkpoint:
        for path, _ in list(model.named_buffers()):
            if path in checkpoint.keys():
                parent, name = path.rsplit(".", 1)
                model.get_submodule(parent)._buffers[name] = checkpoint.get_tensor(path).float()
        with torch.inference_mode(), streamed_weights(model, checkpoint):
            reference = model(sample=[[torch.from_numpy(grid) for grid in motion["grids"]]],
                encoder_hidden_states=torch.from_numpy(motion["context"]), encoder_attention_mask=mask,
                pooled_projections=torch.from_numpy(motion["pooled"]),
                timestep_ratio=torch.tensor([motion["metadata"]["timestep"]], dtype=torch.float32))[0].numpy()
    result = {"unit": 27, "stage": 2, **compare(motion["flow"], reference),
              "seconds": time.monotonic() - started}
    reference.astype("<f4").tofile(output / "reference-flow.f32")
    result["referenceFile"] = "reference-flow.f32"
    print(f"Motion unit 27 / stage 2: relative L2 {result['relativeL2']:.8g}", flush=True)
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--capture", type=Path, required=True)
    parser.add_argument("--source", type=Path, default=Path("build/Neodragon/upstream"))
    parser.add_argument("--weights", type=Path, default=Path(".model-cache/neodragon-source"))
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--motion", action="store_true", help="Also compare captured unit 27 / stage 2 flow")
    parser.add_argument("--validate-only", action="store_true", help="Check capture and source/weight integrity without inference")
    args = parser.parse_args()
    if args.output.exists():
        parser.error("Use a new output directory; previous results are never overwritten")
    if any(args.output.resolve().is_relative_to(path.resolve()) for path in (args.capture, args.source, args.weights)):
        parser.error("Output must be outside the capture, source, and weights directories")
    args.output.mkdir(parents=True)
    report = {"schemaVersion": 1, "status": "started", "sourceRevision": SOURCE_REVISION,
              "weightsRevision": WEIGHTS_REVISION, "threads": 4, "device": "cpu", "dtype": "float32",
              "relativeL2Limit": RELATIVE_L2_LIMIT,
              "scope": "Selected real-input numerical parity only; not visual quality or full-pipeline equivalence"}
    exit_code = 1
    try:
        manifest, latents, frames, motion, manifest_hash = read_capture(args.capture)
        require(not args.motion or motion is not None, "--motion requires a captured motion stage")
        report["captureManifestSHA256"] = manifest_hash
        report["normalizedLatentsSHA256"] = manifest["normalizedLatentsSHA256"]
        report["motionCaptured"] = motion is not None
        report["motionCompared"] = False
        report["verifiedWeights"] = check_provenance(args.source, args.weights, args.motion)
        if args.validate_only:
            report["status"] = "passed-input-validation"
            exit_code = 0
        else:
            import torch
            torch.set_num_threads(4)
            torch.set_num_interop_threads(1)
            report["torch"] = torch.__version__
            print("Comparing captured frames with the pinned CPU decoder", flush=True)
            report["decoder"] = check_decoder(args.source, args.weights, latents, frames, args.output)
            gc.collect()
            if args.motion:
                print("Comparing captured late-stage motion with the pinned CPU transformer", flush=True)
                report["motion"] = check_motion(args.source, args.weights, motion, args.output)
                report["motionCompared"] = True
            passed = report["decoder"]["withinThreshold"] and report.get("motion", {}).get("withinThreshold", True)
            report["status"] = "passed-numerical-parity" if passed else "numerical-mismatch"
            exit_code = 0 if passed else 2
    except Exception as error:
        report["status"] = "failed"
        report["error"] = f"{type(error).__name__}: {error}"
        print(report["error"], file=sys.stderr, flush=True)
    finally:
        report["processLifetimeMaxRSS"] = resource.getrusage(resource.RUSAGE_SELF).ru_maxrss
        report["maxRSSUnit"] = "bytes" if sys.platform == "darwin" else "KiB"
        (args.output / "report.json").write_text(json.dumps(report, indent=2, allow_nan=False) + "\n")
        print(f"{report['status']}: {args.output / 'report.json'}", flush=True)
    return exit_code


if __name__ == "__main__":
    sys.exit(main())
