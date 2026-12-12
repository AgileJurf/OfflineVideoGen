# Nine-second quality investigation — December 11, 2026

Status: **blur and reflection distortion remain unresolved.** Cloud Builds
60, 62, 63 and 64 completed genuine nine-second generation, but no quality
candidate passed visual acceptance. Build 64 passed all ten selected engineering
tests and produced nine seconds of video with real audio. The higher-precision
continuation encoder fixed its measured numerical discrepancy in Build 63, but
did not repair the visible artifacts. No rejected candidate has been exposed in
the app or released as a quality fix. Release 59 and its working model remain
the rollback baseline; the normal generation path remains fully local.
Work is isolated on `codex/nine-second-quality`, starting at
`1f50c159926e3e3e6e3f90acf8025de9bdfe3075`.

| Cloud experiment | Engineering result | Visual decision |
| --- | --- | --- |
| 60: full-history baseline and anchored recent context | Both nine-second AV jobs completed | Anchored candidate rejected: dark/cyan banding |
| 61: four-second continuation pilot | Completed | Promising short pilot only |
| 62: nine-second continuation | Seven tests passed | Rejected: patterned sky, saturation and lost detail |
| 63: FP32 continuation encoder | Six tests passed; numerical gates passed | Rejected: late artifacts remain |
| 64: continuous recent context | Ten tests passed; nine-second AV completed | Rejected: bent reflection and new sky bands |

The official [model card](https://huggingface.co/Qualcomm-AI-Research/Neodragon)
describes a 49-frame, two-second target at 320 × 512 and BF16 precision, and
explicitly lists physically accurate motion as a limitation. Nine-second quality
is therefore an extrapolation beyond that published target. The experiments
support investigating long-history conditioning and precision further; they do
not prove that either is a sufficient fix or that the defect is solely a runtime
bug. Cloud CPU simulation also cannot certify physical-iPhone thermal behavior.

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

The native Intel CPU replay subsequently ran the same head8 packages and actual
captured inputs. It differed from the Cloud result by 1.3560% relative L2, but
matched the upstream Float32 reference much more closely: **0.08843%**, RMSE
**0.000665921**. All 18 blocks produced finite outputs. Time embedding and patch
preparation differed from the reference by only 0.0000117% and 0.01976%,
respectively. The flow comparison therefore does not identify a conversion-graph
defect by itself. An exact follow-up of the native Swift mask/RoPE preparation
matched upstream bit for bit (zero unequal elements in mask, cosine and sine).
Platform-dependent reduced-precision execution remains a hypothesis.
No model precision update has been justified or activated by these results.

Two earlier diagnostic attempts failed before transformer evaluation: one was
blocked from Core ML's temporary working directory, and the second aborted in
the Python/Core ML bridge. A native Swift prediction helper bypassed that bridge
and completed the calculation. These are analysis-tool failures, not newly
observed app crashes. The successful replay took 460.59 seconds on this Intel
Mac; it is neither a complete video-generation time nor an iPhone benchmark.
Parent-process peak RSS was 1,289,916,416 bytes, excluding native child processes.
The saved block states are hash-bound for follow-up comparisons.

Full numerical reports, input identities and frame hashes are preserved in
`docs/benchmarks/nine-second-quality/cloud60-upstream-*.json`; large tensors and
rendered comparisons remain in the ignored Cloud60 evidence directory.
The native replay report is `cloud60-native-motion-replay.json` alongside them.
The geometry and FP16-representability audit is `cloud60-geometry-audit.json`.

The next corrective change depends on the motion trace and generated evidence.
Physical
phone quality, memory and thermal validation remain pending; the phone is
reserved for another job and iPhone Mirroring is untouched.

## Controlled continuation pilot — Cloud 61

A separate test-only helper prepares a four-second, two-segment experiment using
the existing image encoder and video model. It is not exposed in the app. The
first seven latent units use the original nine-second run's 28-unit noise bank,
including its random-stream advance, so its initial scene can be compared to
Cloud60 without generating another control video. The ordinary denoiser's
default noise allocation is unchanged.

Segment one exports frames 0–47. Its last emitted frame, captured before H.264,
is quantized exactly like the video writer and passed through the existing
image encoder and sampled posterior (seed 43). A fresh seven-unit motion pass
then generates new frames using the original text conditioning. Its causal
decoder resets normally, drops warmup, and omits the reconstructed source frame;
local frames 1–48 become global frames 48–95. One writer encodes 96 genuine
frames at 24 FPS. This is single-frame continuation, not full temporal
conditioning, and it does not preserve velocity context across the join.

The pilot records raw frame hashes, the first segment's latents, boundary frames
45–50, the conditioning image/latent and the omitted reconstruction. The harness
requires the Cloud60 control prefix, media metadata, saving, reopening and export
to pass before visual review. The new lightweight tests cover frame accounting,
noise-bank/RNG preservation and image quantization. They do not establish real
model quality. The manual Cloud plan selects installation, this pilot and its
lightweight checks; it does not rerun the rejected anchored-history candidate.

Cloud Build 61 passed on revision `2632d20f259553536d20da4435cf9f83a918c9e0`,
using the same Xcode 27.2 (27B52) and one iPhone 17 Pro Max simulator. Build ID:
`3c286b2d-cfec-401b-9601-68077a1c96f5`; test action:
`f2a1162d-b72b-44d8-893f-1b83e7ce6860`. It started December 11 at 11:15 PM PST.
Full target build-for-testing passed in 30.9 seconds. Verified model installation
passed in 7m 44s. All five selected tests passed, with no failures or skips.
The generated clip contains 96 distinct raw and decoded frames, 512×320 at
24 FPS for exactly four seconds. Saving, reopening, export and the pinned
Cloud60 prefix checks passed. The allowance was rechecked before starting:
22h 1m available.
The workflow description now accurately refers to the committed test plan and
explicit quality experiments; its identity, signing, SDK and manual-only policy
were retained.

The four-second result merits a nine-second diagnostic trial, not production
acceptance. Two reviews of the actual frames found no gross subject-position
or exposure jump at the 47→48 join, and comparable boat detail with less
smeared reflection detail near four seconds than the baseline. A small
tonal/detail change remains at the join; its adjacent decoded RGB difference
is 2.517/255 versus the run median of 1.397/255. These pixel measures are not
perceptual quality scores. Shoreline softness and a bending/tapering reflection
remain visible before video encoding. Sparse-frame review does not establish
ideal playback cadence. Longer-run accumulation is still untested.

The pilot took 597.971 seconds, with 127.649 seconds reported model loading,
306.782 seconds model prediction and 1,715,121,216 bytes peak sampled process
memory. These are CPU-only Cloud simulator observations, include capture
overhead and do not measure iPhone performance or Core ML service memory.
The Cloud artifact crash bundle contains Apple simulator services only; no
LocalFrames process crash entry was present. The original video is retained.
Measurements are in `docs/benchmarks/nine-second-quality/cloud61-continuation-pilot.json`.
Local source parsing, project-file validation and test-selector checks passed.
Focused native checks of the extracted routing, RNG, quantization and immutable
capture-writing code passed. These are not full-target compilation or inference
tests. The cached local module lacks test access; authoritative target
compilation passed in Xcode Cloud, where the selected XCTest cases run.
The existing app's duration, model selection, generation path and offline
behavior remain unchanged.

## Next bounded Cloud checks

A test-only captured-motion fixture (1,760,133 bytes; no model weights) replays
the same late-stage inputs through the installed head8 and original24 models.
It records exact control reproduction, per-block hashes, finite outputs and
Float32 differences; a pass is not visual-quality acceptance. This isolates
head grouping without generating another full baseline or converting weights.
The resource and helper are included only in the test target.

The next continuation trial will generate five genuine two-second segments,
using the last emitted frame as the next source. The final segment contributes
24 new frames, yielding exactly 216 frames at 24 FPS. It preserves the first
four seconds of Cloud61 as a control. No frames are repeated, crossfaded or
animated deterministically. This is explicitly single-frame continuation;
velocity context is not carried between segments. It remains test-only until
the full video and physical-device behavior have been reviewed.

Before the next bounded run, App Store Connect showed 3h 20m used and
21h 40m available from the included 25-hour allowance. No plan change or
additional compute purchase was made.

Cloud Build 62 started December 11 at 11:53 PM PST on exact revision
`73254a1e8b3440152c44802713772c0dcaf80386`, Xcode 27.2 (27B52),
macOS 27.2.1 (26B131). Build ID `fa968198-be71-418e-9ba9-43d5bbe61ec4`;
test action `5b25f1d6-ccef-4421-b23d-4e0d9ee41af7`. The committed plan selects
installation, captured-motion replay, nine-second continuation and four small
routing/noise/quantization checks. Full build-for-testing passed in 31.3 seconds; all seven selected tests subsequently passed without failures or skips.
A completed head8 replay report and flow are attached before the original24
chain starts, preserving evidence even if the latter terminates.

Build 62 installation passed in 6m 51.7s. The captured-motion replay passed in
1m 42s, and the nine-second continuation test passed in 22m 15.9s. These test
passes establish completed inference and engineering checks, not visual quality.

## Cloud 62 result: nine-second continuation rejected

The result contains 216 distinct raw and decoded frames, 512 × 320 at 24 FPS,
exactly nine seconds, with no audio in this focused experiment. All 87 saved
capture files and the movie passed their recorded SHA-256/size checks. The first
96 raw frame hashes match the earlier four-second pilot exactly. The original
first seven latent units also reproduce the long baseline. Library save,
reopen and export checks passed. No LocalFrames process crash appears in the
simulator crash artifact; unrelated Apple service entries are retained separately.

The five segments retain the boat outline and a more vertical reflection, but
both reviews rejected the complete result. By roughly five seconds, repeated
cloud textures and hard water bands develop. At seven to nine seconds, patterned
sky marks, red/orange saturation and crushed sail/shoreline detail are severe.
These defects are already in pre-encode RGB8 captures. Join positions are fairly
continuous; a subtle detail/tonal change remains. Pixel differences across the
four joins are 2.3655, 2.0997, 2.1744 and 1.9542 on the 0–255 raw RGB scale;
these are descriptive measurements, not quality or motion scores.

Video execution took 1333.893 seconds, including test capture work. Summed model
loading was 251.010 seconds, prediction 677.160 seconds, and sampled process
peak memory 1,714,678,848 bytes. The run performed 94 diffusion evaluations.
These are single CPU-only simulator observations, exclude separate Core ML
service memory, and do not establish phone speed or memory improvements. Thermal
samples were nominal; GPU, Neural Engine and battery use were not measured.

The prepared app continuation engine, Frame Lab controls and associated test08
prototype were archived locally with hashes, then removed from the active diff.
The default Create path and installed-model manifests remain unchanged. No new
TestFlight quality build is justified by this rejected output.

Detailed evidence is in
[cloud62-nine-second-continuation.json](benchmarks/nine-second-quality/cloud62-nine-second-continuation.json).
The original movie/captures are retained under ignored
`build/QA-NineSecondQuality/Cloud62/Pilot`.

## Cloud 62 motion precision isolation

The existing head8 and original24 attention models returned **bit-identical**
outputs for the captured late motion input on the same Cloud runtime. Both also
matched the original Cloud60 flow exactly. Both retain the same 1.3514%
relative-L2 difference from the pinned upstream FP32 reference. Thus attention
head grouping is excluded as the cause of this particular discrepancy; reverting
it would not fix the captured output. This remains one evaluated input, not a
claim of all-model equivalence or a proven explanation of the visual defects.
The complete per-block hashes and comparisons are saved in
[cloud62-motion-replay.json](benchmarks/nine-second-quality/cloud62-motion-replay.json).

## Measured continuation-encoder discrepancy and next gate

A source/capture audit verified all four anchor inputs against the writer's exact
RGB8 clamp/truncation and the next segment's first latent against the saved
conditioning tensor. Upstream explicitly samples the image-encoder posterior;
this is implemented as specified. Posterior standard-deviation RMS is only
4.5–8.4 × 10⁻⁶ versus mean RMS about 2.1, so replacing sampling with its mean is
not supported as a useful fix by these measurements. Export clipping is much
larger than byte quantization on the bright red channel. Neither observation
justifies bypassing the encoder's valid input range.

A new offline replay used the original pinned FP32 encoder on the actual four
captured inputs. Mean relative-L2 differences from Cloud were 1.652%, 1.705%,
1.723% and 1.754%; all exceed the project's 1% diagnostic screen. Full-moment
errors are lower (1.032–1.083%) because large log-variance values dominate that
aggregate. Mean and normalized mean therefore require separate comparison.
This is a numerical lead, **not proof that precision causes the artifacts**.

The next bounded test changes only continuation image encoding to FP32 using the
same pretrained weights and the already-supported T=1 spatial specialization.
It must first reproduce the old encoder's actual captured output and match all
four upstream references within 0.1% relative L2 for full moments, mean and
normalized mean. Only then may it generate another nine-second trial. The
original first-image encoder, first segment, video diffusion, causal decoder,
seeds, text and frame routing remain unchanged. The original control-prefix
assertions remain enabled. The new component is a test-only download and must
not be put in the app manifest or exposed as an improvement without complete
raw/encoded visual review and later physical-device validation.

After Build 62, App Store Connect showed 3h 55m used and 21h 5m available from
25 included hours. The displayed account delta since the preceding check was
35 minutes (rounded account usage, not an exact isolated invoice). No paid
capacity or inference service was provisioned. iPhone Mirroring, the reserved
phone and local simulators were not used for these Cloud experiments.


The isolated FP32 export now exists: 149,682,100 package bytes versus
74,993,918 for the original mixed package. All four actual-input T=1
specialization comparisons passed (maximum mean relative L2 4.20 × 10⁻⁷),
and the traced outputs matched those references exactly. This does not validate
Core ML execution. Conversion took 283.211 seconds on the Intel development Mac;
that is conversion time, not generation performance. The test-only archive is
70,102,446 bytes, SHA-256
`c37fbe5c3efbacd0e70b26a69acf87115e697688ed7924d0f8b25381ed80c225`.
It includes the existing licensing notices and changes no app download manifest.
The next Cloud plan selects installation, one gated encoder/nine-second trial,
and the four existing routing/RNG/quantization checks. Numerical preparation
has a separate journal so its memory/time does not contaminate generation-only
metrics. App-source integration remains withheld.

## Cloud 63 result: numerical repair passed, visual quality rejected

Build 63 (`0334008291069fa893c5ee78fa56e103f58c5de9`) passed all six
selected tests, with no failures or skips. The FP32 continuation encoder matched
the four upstream mean references within 0.000355–0.000416% relative L2; the
full-moment and normalized-mean gates also passed. The unchanged mixed encoder
reproduced all four previous captured outputs bitwise. This corrects the measured
encoder discrepancy, but does **not** fix the late video artifacts.

The actual nine-second output has 216 distinct raw and decoded frames at
512 × 320, 24 FPS. All 87 capture files passed size and SHA-256 verification.
The first 48 raw-frame hashes match Cloud 62. Later frames still develop the
same scalloped sky patterns, excessive saturation, hard water bands and crushed
detail. Both visual reviews rejected it. No app manifest, default generation
path or TestFlight release was changed to use this trial.

Generation took 1366.305 seconds, with 275.313 seconds summed model loading,
683.269 seconds prediction and 1,715,088,384 bytes sampled process peak memory.
These are one-run CPU simulator observations, not phone performance or an
improvement claim. The separate encoder preflight took 11.008 seconds. Its
original report sampled only runner checkpoints (44,718,592 bytes); the journal
observed 641,294,208 bytes across the whole preflight, including preparation.
The helper now includes that journal peak in future reports. Neither measurement
includes separate Core ML service or GPU memory. Original evidence was retained.

See [measured evidence](benchmarks/nine-second-quality/cloud63-fp32-conditioning-measurements.json)
and [independent visual review](benchmarks/nine-second-quality/cloud63-fp32-conditioning-visual-review.json).

## Next bounded experiment: continuous recent motion history

The next Cloud-only trial uses six consecutive recent latent units after the
initial seven-unit control horizon. It omits the stale initial anchor instead
of combining that anchor with a recent window. All output units are retained;
decoding runs continuously. Weights, precision, sampler, seed and random stream
remain unchanged. This is an unvalidated conditioning experiment, not a trained
model improvement or an app setting.

The trial requires the first seven latent units and raw frames 0, 24 and 48 to
match Cloud 60 exactly, then generates actual nine-second video and audio through
the existing local job pipeline. It checks 216 distinct decoded frames, audio
presence, unchanged encoded pictures after audio composition, library reopening
and byte-identical export. Raw late frames and decoded output still require
visual acceptance; passing these checks alone is insufficient.

The same build replays the existing captured motion input and retains five
bounded tensors around the first motion block (31,561,728 bytes total). This
localizes the unresolved numerical difference without repeating additional
model predictions. Original full-history defaults remain unchanged. Production
model downloads occur only in the installation test; all generation and
conditioning execute locally in the Cloud simulator. No phone or local simulator
is used, and no remote inference endpoint is added to the application.

Before the next run, App Store Connect showed 4h 31m used and 20h 29m
available from the same 25 included hours. Cloud 63 added 36 displayed minutes;
this is rounded account usage, not a separate billing measurement. No paid
capacity was purchased. Local syntax, project configuration and all ten test
selectors were checked; 409 native history-policy assertions passed.

## Cloud 64 result: continuous window also rejected

Build 64 (`e79a1a7f1afa012ffdaf82ee0ec537fb6ea85707`) passed all ten
selected tests, with no failures or skips, using Xcode 27.2 (27B52) and the
iPhone 17 Pro Max iOS 27.2 simulator. Installation passed in 7m 25s,
captured-motion replay in 1m 42.6s, and the real nine-second video/audio test
in 21m 27.7s. These are test execution times, not physical phone measurements.

The initial seven latent units and selected raw frames 0, 24 and 48 match the
Cloud 60 baseline bitwise. The output contains 216 distinct decoded frames,
512 × 320 at 24 FPS, with real generated audio. Audio composition preserves
the original encoded video samples, and library reopening/export checks pass.
Both movie hashes and every selected raw capture were verified locally. The
crash bundle contains 45 Apple service reports and no LocalFrames process entry.

Both visual reviews reject this candidate. Some boat detail remains clearer
than full history, but the late reflection still bends into a broad blurred
smear. Repeated sky bands/grid textures become conspicuous, sails darken and
shoreline detail disappears. The same defects occur before H.264 compression
and after decoding the combined movie. No sharper-looking edge metric overrides
these regressions. The candidate is not enabled in Create or offered in a new
TestFlight release.

Video inference took 1261.697 seconds and audio 23.725 seconds; the whole AV
journal spans 1287.059 seconds. Sampled generation process peak was
1,715,088,448 bytes. This is one CPU simulator observation with nominal thermal
samples and no pauses, not a reproducible phone speed, memory or battery claim.
No remote inference calls or production model-manifest changes were added.
The reserved phone, iPhone Mirroring and local simulators were not used.

## Actual-input first motion-block comparison

The new diagnostic retained five finite tensors (31,561,728 bytes total),
verified their hashes, shapes and installation/source provenance, and reproduced
the earlier complete motion output. A separate offline replay then supplied
those **exact Cloud inputs** to the original upstream FP32 first block.
Relative L2 differences were 0.6431% for hidden output and 0.6020% for context.
This localizes part of the numerical difference inside the first block rather
than attributing it only to different auxiliary inputs. It does not establish
which operation dominates or prove the discrepancy causes the visual defects.

The single-block reference forward took 11.113 seconds on the Intel Mac; the
complete verification/import/replay took 143.561 seconds. Process lifetime peak
RSS was 1,790,525,440 bytes. This was neither a complete video generation nor an
iPhone benchmark. The upstream CLI defaults to BF16; the project's FP32 reference
and 1% numerical screen are diagnostic tools, not official quality standards.

See [measured media/timing evidence](benchmarks/nine-second-quality/cloud64-rolling-context-measurements.json),
[actual-input evidence](benchmarks/nine-second-quality/cloud64-actual-input-block0.json),
[motion replay](benchmarks/nine-second-quality/cloud64-motion-replay.json), and
[visual review](benchmarks/nine-second-quality/cloud64-rolling-context-visual-review.json).
The reproducible script is `tools/neodragon/check_captured_block0.py` and reads
only verified local source, weights and captures. Original outputs are retained
under `build/QA-NineSecondQuality/Cloud64`.

After this run, the account showed 5h 6m used and 19h 54m available from the
25 included hours: 35 additional displayed minutes for this check. No capacity
upgrade or paid inference service was used. Blur/reflection quality remains an
open acceptance failure; passing Cloud tests is not a release-quality claim.

## Remaining targeted investigation

Whole-motion FP32 is an unproven diagnostic, not a confirmed fix. The current
head8 packages total about 3.00 GB; a separate FP32 set would add about 6.00 GB
before compiled caches, with unmeasured phone memory and speed. The first-block
error cannot be assigned a percentage contribution to the final-flow error:
later blocks may amplify or cancel it, and the published model uses BF16.

The next bounded numerical experiment would convert only block 0 to FP32
(approximately 340 MB) and replay the same captured step with auxiliaries and
the other 17 blocks unchanged. Both first-block outputs and final flow would
need comparison before deciding whether a complete generated-video test is
justified. This experiment has not been executed. Even a numerical improvement
would require fresh nine-second raw/encoded visual acceptance and physical
iPhone testing before any production update. No replacement weights, trained
adapters, or new download requirement are being advertised as a solution.
