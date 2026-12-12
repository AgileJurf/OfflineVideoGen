# Nine-second quality investigation — December 11, 2026

Status: Cloud Build 60 passed all six integration tests, but the anchored-context
candidate failed visual acceptance and is rejected as a quality fix. Upstream
decoder replay passed the diagnostic tolerance; the last motion stage exceeded
it and is being traced. Release 59 and its working model remain the rollback baseline.
Work is isolated on `codex/nine-second-quality`, starting at
`1f50c159926e3e3e6e3f90acf8025de9bdfe3075`.

The saved Cloud 57 sailboat clip shows progressively softer shoreline/water and
an elongated, distorted reflection. These are visual observations, not proof of
an encoder defect. Its prompt, seed 42, nine-second duration, Default style,
512 × 320 / 24 FPS, model revisions and compute policy are retained for testing.

## Findings before changing inference

The pinned upstream source audit found no confirmed discrepancy in temporal
history, attention masks, rotary positions, sampling stages, latent scaling or
causal decoder warm-up removal. The existing head8 nine-second chain was
bit-identical to the original Core ML chain. The previous two-second detail
prompt experiment had mixed results, including bright speckles; it is not a
validated blur correction.

Existing numerical tests leave two gaps: the upstream decoder comparison used
only two latent frames, and the full motion-chain comparison used synthetic
inputs. Neither establishes correctness on the actual late-video trajectory.

## Added evidence collection

The explicit real-model Cloud test can record ten selected uncompressed Float32
frames, exact RGB8 encoder inputs, all normalized generated latents and the last
motion-stage inputs/output. Hashes bind these files to the manifest. Capture is
available only through an internal test initializer; the normal app initializer
has no capture object. It does not alter tensors, weights, prompts, schedules,
frame count or encoding settings. No inference network service is used.

`tools/neodragon/inspect_quality.swift` reads every encoded frame sequentially,
records actual timestamps and compares the selected RGB8 samples before/after
compression. Edge and contrast measurements are descriptive, not a quality score.
`tools/neodragon/check_generated_trajectory.py` compares the captured actual
inputs with the pinned upstream model, entirely offline. Numerical parity alone
does not establish visual quality or realistic reflections.

`tools/neodragon/compare_quality_captures.py` validates the two capture sets and
checks the unchanged latent/raw-frame prefix. Ten synthetic checks passed:
identical inputs; changed later units; an early-unit mismatch; signed-zero raw
frame mismatch; wrong policy; wrong hash; wrong model revision; missing frame;
overwrite refusal; and output-inside-input refusal. These test the analysis
tool, not real model quality. Temporary fixtures were removed automatically;
the check result was recorded in the development session.

## Validation and next gate

The frozen-source VideoEngine release build passed locally (330.61 seconds;
compilation time, not inference performance). Cloud Build 60 tested revision
`31c73845af2624829ff069e275eb1cff4d585cb4` with Xcode 27.2 (27B52), using the
existing manual real-model workflow. Its build identifier is
`df236e96-ad69-4026-a494-28ee016abcec`; test action
`e4abc729-f8d3-4692-96bf-0e08f8650d51`. Cloud build-for-testing passed in
29.7 seconds. All six selected tests passed, with no failures or skips. The
installation case took a displayed 7m 21.9s; original AV case 28m 15s; candidate
AV case 21m 28.8s. The baseline emitted two runtime warnings about higher-priority
threads waiting on Utility-priority work. Both warnings also occurred in Cloud
57; they do not establish the cause of visual artifacts.

An isolated candidate
keeps the original first-image latent plus the latest five motion latents as
conditioning. It retains every generated output latent and the continuous causal
decoder, and changes neither pretrained weights nor the distilled schedule. The
normal app still uses full history. This candidate may lose motion/occlusion
context or introduce loops; it is not a validated preset or a promised fix.
The model's [official card](https://huggingface.co/Qualcomm-AI-Research/Neodragon)
describes a 49-frame/two-second target; nine-second quality remains extrapolation. The diagnostic run uses
the existing manual real-model workflow, with installation, baseline evidence and anchored-context audiovisual cases,
each generation uninterrupted and capped at 30 minutes. Three lightweight tests
check capture integrity, exact encoder pixels and context selection. Installation
is shared between the two generations; originals remain separate. Production model downloads occur
only in the explicit model-test workflow.

Comparison acceptance checks:

- Verify completed, hash-bound captures; identical prompt, seed, model revisions,
  precision and compute policy, apart from the named history-policy change.
- Require 216 distinct decoded frames, 512 × 320, 24 FPS, nine seconds and exact
  frame timestamps. Distinct hashes alone cannot rule out near-freezes or loops.
- Compare the first seven latent units after reshaping to `[1,16,28,40,64]`
  and selecting `[:, :, :7]`, not a contiguous byte prefix. Require bitwise
  identity, along with raw captured frames 0, 24 and 48. Compare the first 49
  decoded movie frames separately; this latter check includes codec effects.
- Inspect raw and encoded frames at 6, 7, 8 and 8.958 seconds, plus the final
  encoded-frame sequence. Assess reflection geometry, shoreline detail, motion,
  loops and new artifacts. Edge/contrast values are not perceptual quality scores.
- Compare each encoded movie with its own exact RGB8 encoder inputs. Encoding
  differences include color conversion and cannot explain artifacts already in
  the raw frames. Replay the original actual trajectory with the pinned upstream
  decoder and final motion stage before attributing a defect to conversion.

Cloud allowance was checked before starting: 1h 57m used, 23h 3m available out of
25h included. After Build 60 it showed 2h 59m used and 22h 1m available. No extra
hours or services were purchased.

## Cloud 60 measured comparison

Both jobs generated real video and audio using the pinned installed models.
Each exported 216 distinct 512 × 320 frames at 24 FPS over exactly nine seconds.
Both captures completed with all ten raw Float32/RGB8 samples. The first seven
latent units and raw frames 0, 24, 48 are bit-identical between cases. All 216
baseline decoded RGB hashes also match the earlier Cloud 57 output.

| Measured on the Cloud simulator | Original | Anchored candidate |
| --- | ---: | ---: |
| Video inference, seconds | 1670.024 | 1269.067 |
| Complete generation journal, seconds | 1694.571 | 1288.050 |
| Sampled process memory peak, GB | 1.932 | 1.718 |
| Motion-stage memory peak, GB | 1.932 | 1.275 |
| Summed model loading, seconds | 255.251 | 216.804 |
| Summed model prediction, seconds | 967.477 | 694.942 |

These are one paired simulator experiment, not phone benchmarks or a promised
speedup. Run order and shared OS caches can affect timing. Separate Core ML
services are excluded from process memory/CPU measurements; all sampled thermal
states were nominal. GPU, Neural Engine and battery use were not measured.
The candidate is rejected despite the lower observed resource/time values.

Visual review of 13 exact frame samples found some clearer detail around 3–5 s
and removal of the baseline's abrupt final lower-water band incursion. However,
the candidate develops severe dark/cyan drift and vertical stripes across sky
and water at 7–9 s, while retaining the curved, stretched reflection. The defects
are visible in hash-verified RGB8 frames captured **before H.264 encoding**.
Final-frame encoder/decoder RGB mean absolute difference was 2.506/255 for the
original and 1.572/255 for the candidate. This smaller error does not mean better
visual quality; it measures fidelity to each case's own raw generated frame.

The candidate matches the original's first 43 decoded movie frames; small
codec-inclusive differences begin at frame 43, while raw sampled frame 48 is
bit-identical. The changed later video can affect encoder decisions, so this is
not evidence that the early model inputs changed. No exact freezes occurred;
the sampled sequence shows continuing boat motion and no obvious repeated cycle.
Continuous playback/near-loop acceptance is not established by frame hashes.

Detailed timing, model identities, matched operation counts and artifact hashes
are in [cloud60-measurements.json](benchmarks/nine-second-quality/cloud60-measurements.json).
Raw-prefix and encoding comparisons are retained alongside that report. Large
originals and capture tensors remain in ignored `build/QA-NineSecondQuality/Cloud60`.

## Actual-input upstream replay

Both complete captured latent trajectories were decoded through the pinned
upstream Float32 CPU implementation, with no downloads. All ten sampled original
frames were within the project's 1% relative-L2 diagnostic tolerance: 0.337–0.399%.
The candidate's ten frames also passed, with a maximum of 0.426%. Visual review of
the original's final upstream frame reproduced the soft detail and bent reflection.
Neither H.264 encoding nor a large decoder-conversion discrepancy explains those
observed artifacts. Passing this sampled check does not establish full-pipeline
equivalence or acceptable perceptual quality.

The final original motion evaluation (latent unit 27, stage 2, timestep 386),
replayed with its exact captured inputs, exceeded that tolerance: relative L2
**1.3514%**, RMSE **0.0101771**, maximum absolute error **0.0766289**. The older
synthetic-input motion check had relative L2 0.1275%, but exercised latent RMS
near 0.30 rather than the actual history's approximately 1.05–1.26. The actual
error increase is not explained by a small reference norm. No inconsistency in
mask construction, rotary positions, timestep, weight loading or output layout
has yet been identified. The old report also lacks the package fingerprints
needed to treat it as an exact runtime comparison.

This is a diagnostic mismatch, not proof that it causes the blur. The 1% limit
is a project screening threshold; the upstream command defaults to BF16, and
also allows FP16 or FP32. The app uses mixed precision, including FP16 linear
and matrix multiplications. The next check reproduces the captured calculation
with the installed partitions and traces individual blocks before changing
precision. Merely substituting the upstream final-stage flow changes the last
latent's mean by only −0.000232; that one-step comparison cannot establish the
effect of accumulated errors across a complete generation.

Full numerical reports, input identities and frame hashes are preserved in
`docs/benchmarks/nine-second-quality/cloud60-upstream-*.json`; large tensors and
rendered comparisons remain in the ignored Cloud60 evidence directory.

The next corrective change depends on the motion trace and generated evidence.
Physical
phone quality, memory and thermal validation remain pending; the phone is
reserved for another job and iPhone Mirroring is untouched.
