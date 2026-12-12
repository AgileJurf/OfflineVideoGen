#!/usr/bin/env python3
"""Compare control integrity in baseline and experimental nine-second captures.

Both captures are validated by check_generated_trajectory.read_capture. No model
is loaded or executed. The expected identical prefix is latent units 0–6 and
the captured raw frames 0, 24, and 48. Other selected-frame differences are
descriptive Float32 differences, not perceptual scores or quality acceptance.

Usage: python tools/neodragon/compare_quality_captures.py --baseline BASELINE \
    --candidate CANDIDATE --output NEW_OUTPUT
For valid CLI arguments, exit codes are 0 = control prefix identical,
2 = control prefix differs, 1 = invalid capture or execution failure.
CLI usage errors also return 2. None indicates accepted video quality.
"""
import argparse
import hashlib
import json
from pathlib import Path
import sys

from check_generated_trajectory import (
    FRAME_INDICES, SOURCE_REVISION, WEIGHTS_REVISION, read_capture, require,
)

BASELINE_POLICY = "full-history-v1"
CANDIDATE_POLICY = "anchored-recent6-v1"
CONTROL_FRAME_INDICES = [0, 24, 48]


def differences(baseline, candidate):
    import numpy as np
    require(baseline.shape == candidate.shape, "Paired tensor shapes differ")
    require(bool(np.isfinite(baseline).all() and np.isfinite(candidate).all()),
            "Paired tensors must be finite")
    left = np.ascontiguousarray(baseline, dtype="<f4")
    right = np.ascontiguousarray(candidate, dtype="<f4")
    changed = left.view("<u4") != right.view("<u4")
    delta = right.astype(np.float64) - left.astype(np.float64)
    numerator = float(np.linalg.norm(delta))
    denominator = float(np.linalg.norm(left.astype(np.float64)))
    relative = numerator / denominator if denominator > 0 else (0.0 if numerator == 0 else None)
    return {
        "shape": list(left.shape),
        "bitwiseIdentical": not bool(changed.any()),
        "differingFloat32BitPatterns": int(np.count_nonzero(changed)),
        "baselineFloat32SHA256": hashlib.sha256(left.tobytes(order="C")).hexdigest(),
        "candidateFloat32SHA256": hashlib.sha256(right.tobytes(order="C")).hexdigest(),
        "meanAbsoluteError": float(np.mean(np.abs(delta))),
        "rmse": float(np.sqrt(np.mean(delta ** 2))),
        "maxAbsoluteError": float(np.abs(delta).max()),
        "relativeL2ToBaseline": relative,
    }


def compare_captures(baseline_directory, candidate_directory):
    import numpy as np
    require(baseline_directory.resolve() != candidate_directory.resolve(),
            "Baseline and candidate must be separate capture directories")
    baseline = read_capture(baseline_directory)
    candidate = read_capture(candidate_directory)
    for capture, expected in [(baseline, BASELINE_POLICY), (candidate, CANDIDATE_POLICY)]:
        manifest = capture[0]
        require(manifest.get("historyPolicy") == expected,
                f"Expected historyPolicy {expected!r}")
        require(manifest["sourceRevision"] == SOURCE_REVISION
                and manifest["weightsRevision"] == WEIGHTS_REVISION,
                "Capture provenance differs from the pinned source/weights")

    def identity(directory, capture):
        manifest, _, _, motion, manifest_hash = capture
        return {"directory": str(directory.resolve()), "manifestSHA256": manifest_hash,
                "historyPolicy": manifest["historyPolicy"],
                "sourceRevision": manifest["sourceRevision"],
                "weightsRevision": manifest["weightsRevision"],
                "normalizedLatentsSHA256": manifest["normalizedLatentsSHA256"],
                "motionCaptured": motion is not None}

    # Time is axis 2, inside the channel-major tensor. The first seven units
    # are not a contiguous prefix of the original [1,16,28,40,64] file.
    baseline_prefix = baseline[1][:, :, :7, :, :]
    candidate_prefix = candidate[1][:, :, :7, :, :]
    prefix = differences(baseline_prefix, candidate_prefix)
    prefix["latentIndices"] = list(range(7))
    prefix["selection"] = "[:, :, 0:7, :, :] from [1,16,28,40,64]"
    prefix["differingLatentIndices"] = [
        index for index in range(7)
        if not np.array_equal(
            baseline_prefix[:, :, index].view(np.uint32),
            candidate_prefix[:, :, index].view(np.uint32))
    ]
    frames = [{"index": index, "expectedIdenticalControlFrame": index in CONTROL_FRAME_INDICES,
               **differences(baseline[2][index], candidate[2][index])} for index in FRAME_INDICES]
    control_frames = [item for item in frames if item["expectedIdenticalControlFrame"]]
    matched = prefix["bitwiseIdentical"] and all(item["bitwiseIdentical"] for item in control_frames)
    return {
        "baseline": identity(baseline_directory, baseline),
        "candidate": identity(candidate_directory, candidate),
        "controlIntegrity": {
            "bitwiseIdentical": matched,
            "latentPrefix": prefix,
            "capturedFrameIndices": CONTROL_FRAME_INDICES,
            "differingCapturedFrameIndices": [item["index"] for item in control_frames
                                               if not item["bitwiseIdentical"]],
            "scope": "Direct raw-frame evidence covers indices 0,24,48, not every frame in 0–48.",
        },
        "selectedFrameDifferences": frames,
    }


def main(arguments=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--baseline", type=Path, required=True)
    parser.add_argument("--candidate", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args(arguments)
    if args.output.exists():
        parser.error("Use a new output directory; existing evidence is never overwritten")
    if any(args.output.resolve().is_relative_to(path.resolve()) for path in (args.baseline, args.candidate)):
        parser.error("Output must be outside both capture directories")
    args.output.mkdir(parents=True)
    report = {
        "schemaVersion": 1, "status": "started",
        "scope": "Control-integrity comparison and descriptive raw Float32 differences only. No perceptual quality score or automatic quality acceptance.",
        "provenanceScope": "Capture declarations and file hashes validated; no model files loaded or inference performed.",
        "differenceUnits": "Raw Float32 values, candidate minus baseline. Latents are normalized diffusion latents; frames are unclipped decoder RGB.",
        "relativeL2Definition": "L2(delta)/L2(baseline); null when baseline norm is zero and numerical delta is nonzero.",
        "qualityAcceptance": "not assessed",
    }
    exit_code = 1
    try:
        report.update(compare_captures(args.baseline, args.candidate))
        matched = report["controlIntegrity"]["bitwiseIdentical"]
        report["status"] = "control-prefix-identical" if matched else "control-prefix-mismatch"
        exit_code = 0 if matched else 2
    except Exception as error:
        report["status"] = "invalid-input-or-execution-failure"
        report["error"] = f"{type(error).__name__}: {error}"
        print(report["error"], file=sys.stderr)
    finally:
        destination = args.output / "report.json"
        destination.write_text(json.dumps(report, indent=2, allow_nan=False) + "\n")
        print(f"{report['status']}: {destination}")
    return exit_code


if __name__ == "__main__":
    sys.exit(main())
