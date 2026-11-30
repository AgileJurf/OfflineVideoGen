# Nine-second decoder memory investigation

Updated November 30, 2026. Development branch: `codex/neodragon-decoder-lifetime`.
Rollback source: Build 52, `9986261678ecac0b832bf0c418b7ca8c729b0b98`.
No model weights, sampling schedules, attention partitions or audio models are changed.

## Scope

This report documents source changes and local synthetic tests only. Private
physical-device journals and their measurements are excluded from the public
repository. Physical iPhone acceptance is a separate, pending validation step.

## Candidate change and limits

The old decoder kept Core ML-backed history values and converted output tensors
outside the prediction autorelease pool. Async recursive decoding could retain
those wrappers beyond the operation that created them. This is a potential
retention mechanism. Its effect on iPhone requires physical-device validation.

The candidate uses `neodragon-streaming-owned-readback-v2`:

- Scope tensor conversion, finite validation and CPU readback in local
  autorelease pools.
- Make independent Float32 copies of output and the three histories for each
  recurrent decoder stage. Leave Core ML objects behind before recursive work
  or an encoder suspension.
- Retain all causal history values exactly. The persistent history arrays total
  55,050,240 bytes by shape; that number is not a runtime peak measurement.
- Preserve model precision, causal order, normalization, seven warm-up frame
  removal, output dimensions and native frame rate.
- Scope the encoder's scalar readback as well. Preserve writer behavior,
  streaming output, cancellation and all memory/thermal protections.
- Journal the decoder policy, completed latent units and actual decoded-frame
  count. Update the visible current-unit label before starting that unit.

No memory threshold is raised, no iOS warning is ignored, no history is cleared,
and no partial video is presented as a successful nine-second generation.

## Validation status

**LocalFrames 0.1.0 (53) is available through the existing internal TestFlight
group.** At source `cb7cd9abb2e1c8bff0996c203babbb1ff538b2a3`, Xcode Cloud
analysis, unit/UI tests, archive and automatic internal distribution passed:
**61 tests passed, five model-dependent tests skipped, zero failures**. This
uses Xcode 27.2 (27B52), macOS 27.2.1 (26B131), and the iPhone 17 Pro Max /
iOS 27.2 simulator. All three new readback tests passed on this runner.
Physical iPhone nine-second generation remains a device trial.

The signed local regression suite passed 54 tests, with five model-dependent
tests skipped and zero failures. All three new readback tests passed, including
strided source deallocation, shape/finite rejection and Float16 preservation.
The ten audio tests and 17 library, settings and migration tests also passed.
This used Xcode 16.4 and an iPhone 16 Pro Max / iOS 18.6 simulator, not a phone.

Decoder reference comparisons are recorded below. Simulator and Mac results
do not certify physical iPhone memory use.
Nine-second generation remains a physical-device trial until a complete job,
playback and export pass on the phone.

## Initial frame-only comparison

The fixed fixture contains 28 latent units. A 12-unit prefix yields 89 native
frames and uses the same input fingerprint in each matched run. All tests use
unchanged precompiled decoder weights on a MacBookPro15,1, Intel i9-9980HK,
16 GiB RAM, macOS 15.8.3. These probes include hashing/reference validation and
are not isolated generation speed benchmarks.

| Runtime / requested compute units | Frames | Wall time | Sampled peak process footprint | Maximum relative L2 against CPU reference |
| --- | ---: | ---: | ---: | ---: |
| Build 52 / CPU | 89 | 201.361 s | 455,282,688 B | 0 |
| Build 52 / CPU + GPU | 89 | 188.166 s | 549,781,504 B | 0.00239295 |
| Candidate / CPU + GPU | 89 | 290.957 s | 501,882,880 B | 0.00239295 |

All 89 candidate frame hashes match the Build 52 CPU/GPU run byte-for-byte.
Both CPU/GPU runs have the same small difference from the independent CPU
reference (maximum absolute error 0.00433403). This establishes unchanged
numerical output for the tested sequence; it is not a perceptual quality score.

The candidate was slower overall in this probe. Its separately timed model
predictions were 7.028 seconds versus 15.214 seconds, but these figures omit
readback, copies, reference comparison and other work. They must not be used
to claim a generation speedup. The copy-based lifetime boundary is being tested
for correctness and bounded memory, not promoted as a speed optimization.

Both baseline configurations completed on the Intel Mac. Core ML, the OS and
allocator differ from the phone. A second check adds the actual production
MP4 writer to the frame comparison; its results are reported separately. The interrupted initial 28-unit frame-only
probe is excluded from completed results.

## Production decoder plus MP4 writer check

Both runs use the same fixture and unchanged compiled weights with CPU/GPU
requested. They execute the real `VideoEncoder`, then use AVAssetReader to
decode the exported movie and validate its media properties. They are synthetic
latent checks, not newly generated text-to-video scenes.

| Runtime | Latent units / native frames | Verified exported frames | MP4 duration | Wall time including reference checks | Sampled peak footprint |
| --- | --- | ---: | ---: | ---: | ---: |
| Build 52 | 12 / 89 | 88 | 3.666667 s | 170.272 s | 522,878,976 B |
| Candidate | 28 / 217 | 216 | **9.000 s** | 562.696 s | **505,712,640 B** |

Both exports decode successfully at 512 × 320 and 24 FPS. All 217 candidate
frames are finite and pass the CPU reference tolerance (maximum relative L2
0.00239295); all 89 frames in the overlapping baseline prefix are byte-identical.
The candidate's process lifetime peak was also 505,712,640 bytes. The baseline
lifetime peak was 528,093,184 bytes. These figures include this process only,
not separate Core ML services. Host thermal state was fair.

The unequal run lengths are deliberately not presented as a speed comparison.
A successful nine-second synthetic export does not certify physical-device
generation. Physical acceptance requires an actual generation run on the
phone; any resulting journal remains private unless sharing is authorized.

The measured binary predates only a small progress fix that carries the last
measured ETA forward when announcing the next unit. No tensor, causal history,
model, encoder or sampling operation changed afterward. The final source is
compiled separately. Measured source fingerprints and numerical results are
in `docs/benchmarks/neodragon-decoder-2026-11-30`.

## Release state

The source-only candidate preserves installed video/audio models and media; no
new model package is needed. The final app candidate is on the dedicated branch
and has not been merged into the production branch.

Build 53 completed the existing manual Cloud workflow and its automatic
internal TestFlight post-action. Testing notes were saved and status **Testing**
was verified in the existing internal group. No external distribution or App
Store submission was performed. `cloud-build-53.json` records the technical
results. Build 52 remains the rollback source checkpoint; no production-branch
merge was performed. No additional model download is required.

The physical-device checklist remains outstanding; simulator completion is not
physical inference validation.

## Physical acceptance checklist

Use a neutral fixed scene: “A small sailboat glides across a calm lake at sunrise.”
Keep Default style and seed 42, with the same installed attention component.
No model reinstall is required for this source-only change.

1. Update to **LocalFrames 0.1.0 (53)** in TestFlight. Confirm the library and
   installed video/audio models remain intact.
2. Enable Airplane Mode and switch Wi-Fi off. First run nine seconds with
   **Generate with sound off** to isolate the decoder change.
3. Keep the app in the foreground. Record completion or the exact last stage.
   Export the benchmark journal even if generation stops. Confirm a completed
   file plays for nine seconds at 512 × 320 / 24 FPS and exports correctly.
4. Then test a separate two-second job with **Generate with sound on**. Confirm
   the silent original and the combined copy both remain and the latter plays
   sound. Installing audio alone does not enable this option.
5. Test longer audiovisual jobs only after those independent checks pass.
   Record sound quality separately from numerical or performance measurements.

Physical-device validation remains separate from these Mac checks. GPU/ANE
utilization and actual operation placement are unmeasured. No iPhone speedup or successful nine-second generation is claimed.
