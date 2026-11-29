# Neodragon nine-second device trial

Updated 2026-11-29. Five-second completion is confirmed from the supplied
Build 49 phone journal, video metadata and locally decoded MP4. Nine seconds is
an explicit experimental test, not a validated duration or quality preset.

## Five-second evidence

The run used Build 49 (`c31d1b807ec6bfe47f806d2782321c84c64f5fc5`), iPhone18,2
(iPhone 17 Pro Max), iOS 27.3 (24C5049f), seed 42, Default style and no upstream
detail modifier. Its profile was `neodragon-hybrid-motion-head8-cpu-v1`, with
`motionTensorTransfer: independent-float32-v1`. The installed weights remain
`5bdc87a4895a4fd148ca14c03181345d278d1040`.

| Measurement | Observed result |
| --- | ---: |
| Successful output | 5.000 s, 512 × 320, 24 FPS |
| Decoded / unique decoded frames | 120 / 120 |
| Generation elapsed time | 436.551 s |
| Summed model loading time | 72.429 s |
| Summed model prediction time | 184.161 s |
| Peak sampled process footprint | 4,847,373,280 B |
| Distinct executed partitions | 168 |
| Loads / predictions | 1,758 / 1,758 |
| Diffusion evaluations / motion stages | 49 / 45 |
| Recorded thermal states | Nominal only |
| Recorded memory warnings / pauses | 0 / 0 |

All 3,516 load/predict begin events have matching end events. The journal ends
with success and the saved video identifier matches the metadata. The peak
sample was during first-image VAE partition
`ssd_vae_decoder_up_blocks_3_resnets_0`, about 31.5 seconds into the run. It was
not during the longest motion attention operation. Loading and prediction sums
do not include every part of wall time; they are not additive estimates of the
next run's duration.

This is one completed run, not a repeated or matched speed comparison. The
network state was not supplied, so this particular run is not labeled an
Airplane Mode test. CPU/GPU utilization and internal Core ML workspace peaks
were not measured by Instruments. The journal's sampled footprint can miss
shorter memory peaks.

Subjective inspection of the first and last frames shows substantial changes
in rendering style, scene detail and subject appearance. Frame uniqueness
establishes pixel variation, not identity preservation, visual quality or
motion consistency. Longer-video quality remains a separate acceptance gate.
Private prompts, journals, videos and inspection images stay in ignored local
build storage; they are not included in the public source repository.

## App change and rollback

The optional attention package already contains the converted two-to-nine-second
tensor range. This revision lifts the previous five-second phone-trial cap to
nine and adds **Run 9-second attention trial** in Frame Lab. Create and Models
label six through nine seconds as experimental. An installed attention update
does not need another model download.

Both the app and engine check the duration against verified variant metadata,
the base package's matching maximum, and the existing CPU motion policy. Tests
reject durations outside two through nine seconds, a shorter base package and
an incompatible compute policy. Saved duration/profile preferences survive
relaunch. The current original package, weights, mixed precision, full temporal
context, sampling schedule, independent tensor transfers, streaming decoder,
thermal protection, memory cancellation and local library are unchanged.

The working Build 49 source is preserved at `baseline/testflight-build-49`.
The original model stays installed and can be selected by switching the
attention trial off. This work is isolated on
`codex/neodragon-nine-second-trial`; no production merge is authorized here.

## Nine-second geometry and existing conversion checks

At 24 FPS, the requested output is 216 frames. The causal VAE uses 28 latent
units, decodes 217 native frames and exports the requested 216-frame prefix.
The hybrid schedule performs four first-image evaluations and three evaluations
for each of 27 new latent units: 85 total. This is genuine autoregressive video
generation using prior latent history.

All 18 optional attention blocks previously passed minimum/maximum conversion
checks. The nine-second complete motion-chain fixture had relative L2 error
0.001275133 against the original Float32 transformer and was bit-identical to
the original Core ML conversion for those inputs. That fixture used real
prompt embeddings and deterministic synthetic latents, not a generated
nine-second video. See [the attention validation record](NEODRAGON_ATTENTION_TRIAL.md).

## App validation

Local Xcode 16.4 / iOS 18.6 simulator unit run: **41 passed, five intentionally
skipped full-model tests, zero failures**. The result bundle is
`build/NeodragonNineSecond/LocalTests-1.xcresult`. Simulator tests do not execute
the downloaded production model or establish iPhone inference success.

Xcode Cloud **Build 50** passed source
`7c5089cabb391cf7ba28a7803788d4fb7f9cd7cc` on Xcode 27.2 (27B52), macOS
27.2.1 (26B131), using the existing manual Liquid Glass development workflow.
All **41 unit tests and six UI tests passed**, with five intentional full-model
skips and zero failures. Analysis, the signed archive and internal TestFlight
delivery succeeded. The build used **nine compute minutes** and ran for seven
minutes. The included allowance was checked before starting: 19 h 48 m available.
No plan upgrade or paid service was used.

Version **0.1.0 (50)** is **Testing** in the existing Personal Device Testing
internal group. The nine-second instructions are saved in What to Test.
Physical nine-second acceptance is pending; Cloud success is not an inference
result. The public source branch was not merged into production.

### Connected-device attempt

The iPhone was detected over USB, paired, with Developer Mode enabled. The
local Mac has Xcode 16.4 on macOS 15.8.3; the phone runs iOS 27.3 (24C5049f).
Targeted developer access to Local Frames failed with CoreDeviceError 12040:
the installed developer disk image lacks the device variant. Apple's documented
`xcodebuild -runFirstLaunch -checkForNewerComponents` check completed, but the
same mount failure persisted on retry.

iPhone Mirroring was also checked. After temporarily enabling the Mac's Wi-Fi
radio, it requested **Unlock Your iPhone** before allowing use on the Mac.
The user was away from the phone, so no phone trial could be started. The Mac's
original Wi-Fi-off setting was restored. No phone settings or generated content
were changed. Remote mirroring would also need its wireless connection maintained;
an Airplane Mode / Wi-Fi-off acceptance run requires separate on-phone control.

## Physical-device checklist

1. Install LocalFrames **0.1.0 (50)** from internal TestFlight over the current app. Keep the
   working base and already installed optional attention package.
2. In Settings → Frame Lab → Run a reproducible baseline, select Sailboat,
   seed 42. The test uses Default style and disables detail conditioning.
3. Retain a matched five-second attention clip/journal for comparison. The
   newly supplied five-second result proves completion but used another prompt.
4. Enable Airplane Mode and explicitly turn Wi-Fi off. Start **Run 9-second
   attention trial** and keep the app foreground. Record starting temperature
   state, power mode and charging conditions; keep comparisons similar.
5. Confirm playback and export. Retain the MP4, metadata and benchmark journal.
   Report completion, elapsed time and any final error or interruption stage.
6. Inspect early, middle and late frames for subject, environment and style
   drift. A successful MP4 is not automatically a quality pass.

Do not turn off memory or thermal protection to complete the test. The current
engine can pause while alive, but does not yet save a recoverable generation
checkpoint after process termination. Nine-second speed and peak memory remain
unmeasured until this device run completes.

## Route to eighteen seconds — research, not implemented

The installed Core ML motion packages and runtime reject durations above nine
seconds. Eighteen seconds needs a separately versioned conversion of all 18
motion blocks with larger input, mask and rotary-position ranges, plus matching
metadata/runtime validation. The 150 shared components are candidates for reuse;
their compatibility must be tested rather than assumed.

Extending the current geometry would require 55 latent units, 433 decoded
frames, a 432-frame export at 24 FPS, and 166 hybrid diffusion evaluations.
At the largest stage, full image-plus-text token count would grow from 2,568
to 3,648. A dense attention score matrix would therefore have about 2.02 times
as many elements. This is a shape calculation, not a prediction that the
phone's entire memory footprint or elapsed time doubles. Later stages process
more history, while the first-image cost is largely fixed.

The recommended order is: validate nine seconds on the phone; add interruption
checkpoints that preserve latents, random-generator state, conditioning and
exact model/profile versions; then screen the expanded conversion and advance
through longer device trials before exposing eighteen seconds. Checkpointing
improves recoverability, not per-operation peak memory. If attention still
exceeds memory, evaluate a numerically checked smaller attention workspace.
Shortening context or resetting history requires separate quality validation.

Implementation detail for that future work: the current denoiser draws its
initial noise array for the full requested duration before generating motion.
Changing duration changes channel offsets and consumes a different number of
random values. The same seed at nine and eighteen seconds therefore does not
guarantee an identical nine-second prefix. A recoverable job needs its original
target duration, initial noise (or exact reproducible layout), completed latent
history, and both the random stream state and cached Box–Muller spare value.
Extending an already completed clip is a separate continuation operation; it
must retain the generated latents instead of starting a new job with the same
seed. The denoiser and streaming decoder also contain explicit 28-latent guards
that would need validated expansion. None of those guards change in Build 50.

The upstream [Neodragon reference implementation](https://github.com/Qualcomm-AI-research/neodragon/blob/main/README.md)
describes a hybrid first-image plus distilled motion pipeline and configurable
frame counts. It does not certify eighteen-second performance or consistency on
this iPhone. Larger tensor ranges alone do not establish long-form quality.
Independent clips, repeated frames and slowed playback are not substitutes for
continuing the generated scene. No new weights, paid service or remote inference
is part of the nine-second revision or required by this proposed local route.
