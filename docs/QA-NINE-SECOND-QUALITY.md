# Nine-second quality investigation — December 11, 2026

Status: investigation in progress. No blur/reflection fix or quality improvement
is claimed yet. Release 59 and its working model remain the rollback baseline.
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

## Validation and next gate

Local compilation and targeted Cloud tests are pending. An isolated candidate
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

Cloud allowance was checked before starting: 1h 57m used, 23h 3m available out of
25h included. No extra hours or services were purchased.

The next corrective change depends on evidence: compression loss, decoder
conversion error, motion conversion error, or native checkpoint drift. Physical
phone quality, memory and thermal validation remain pending; the phone is
reserved for another job and iPhone Mirroring is untouched.
