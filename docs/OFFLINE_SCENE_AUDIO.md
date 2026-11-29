# One-prompt offline audio and video

Development branch: `codex/offline-scene-audio`, based on the Build 50 checkpoint (`416c275`, app source `7c5089c`). Updated November 29, 2026. No production-branch merge.

## Current status

**LocalFrames 0.1.0 (52) is available in the existing internal Personal Device Testing group.** Xcode Cloud analysis, tests, archive and internal TestFlight post-action succeeded at `9986261678ecac0b832bf0c418b7ca8c729b0b98`: **58 passed, 5 model-dependent tests skipped, zero failures**, using Xcode 27.2 (27B52) and the iPhone 17 Pro Max / iOS 27.2 simulator. Simulator success does not certify physical-device audio inference.

The optional Stable Audio Open Small Core ML runtime now generates real sound locally. Original-checkpoint numerical checks, exact tokenizer comparisons, a native Swift Mac audio generation, and AVFoundation media composition have passed. This is an **internal iPhone device trial**, not a claim that audio generation has passed on the iPhone. Listening quality and prompt adherence remain unreviewed.

The capability is scene ambience and sound effects conditioned on the original text prompt. It does not inspect video frames, synchronize dialogue, generate lip sync, or guarantee event timing. No prompt, video, or sound is uploaded for inference. Video generation stays unchanged and is the default until the optional audio model is installed and “Generate with sound” is enabled.

## User workflow and data preservation

1. In Models, read the audio license and confirm the optional download: **1,618,038,935 bytes**, with **7 GB free** requested for preparation. Nothing downloads automatically. The package uses the Stability AI Community License; the UI identifies “Powered by Stability AI.”
2. Enable **Generate with sound** under Create → Generation settings. Use one English scene prompt, duration and seed. The audio tokenizer checks its own 64-token limit, including EOS, before the long video job. Overflow is an explicit error; nothing is silently truncated.
3. The existing video engine runs and saves the silent original to Library. Its function-local model runners return before audio loads.
4. Text encoding, duration conditioning, audio diffusion, and waveform decoding run sequentially on the device. Only the audio DiT stays loaded across its eight predictions. There is no canned sound, tone, TTS or network fallback.
5. AVFoundation encodes AAC and creates a separate MP4 with compressed-video passthrough. It trims sound to the video's duration without looping or stretching it. The original stays intact.
6. The combined Library item links to its original and records audio prompt, seed, revision, precision, sampler, generation time and composition time. Existing video metrics continue to describe only video inference.

Audio failure/cancellation after saving the original reports a **partial** result, preserves the video, and cleans only the job's own temporary files. Audio retry/resume is not implemented yet. An interruption after the original save likewise leaves that original available. Optional audio removal deletes only its dedicated model directory, not either video, video weights, preferences or history.

The progress log shows real model stages and diffusion steps. The video-only ETA is suppressed for combined jobs because it does not estimate sound work. No total job ETA is fabricated. Existing thermal, foreground, memory-warning, cancellation and storage safeguards remain active. A single Core ML prediction is not forcibly interrupted; cancellation is observed at its next safe boundary.

## Model, precision and source audit

Upstream: [Stable Audio Open Small](https://huggingface.co/stabilityai/stable-audio-open-small), revision `ea2772170fc06f80dfd02bea6e57a44d9d4bc9d3`. The user-approved checkpoint downloaded to Downloads was copied into ignored research storage and verified:

- Size: **1,676,829,212 bytes**.
- SHA-256: `0ee8b9edbe3104cb079dd163b62589d67d9c321ea8942cbbd81e6f7d3f390be2`.
- The original user download is preserved. No credentials or contact details are stored in Git.
- Official inference configuration: T5-base, 64 tokens; 16-layer, eight-head, 1024-width audio DiT; 64 × 256 latent; Oobleck waveform decoder; 44.1 kHz stereo. `rf_denoiser`, eight-step linear ping-pong, guidance 1. Duration is normalized over 0–256 seconds.
- The original DiT weights are Float32; the original VAE weights are Float16. The port uses FP32 masked T5/DiT and FP16 duration/decoder. All four components request CPU execution in this first compatibility trial. GPU/ANE benefit is unmeasured.
- Upstream supports up to approximately eleven seconds; this app accepts only video-request durations 2–9 seconds. That tensor range does **not** certify any duration on iPhone. Two seconds is the first acceptance test.

The [public Core ML conversion code](https://github.com/john-rocky/CoreML-Models/blob/0490c7b03934dd9cae7b54c07e6a956e88e76e29/conversion_scripts/convert_stable_audio.py) was audited at `0490c7b03934dd9cae7b54c07e6a956e88e76e29`; three archives originate from its `stable-audio-v1` release. Their original SHA-256 hashes are pinned in `tools/scene_audio/source-lock.json`. The audited source is not at the release tag, so numerical comparison does not establish byte-for-byte build provenance.

Local Frames corrects four issues in that sample integration:

- A separate FP32 T5 conversion supplies the original attention mask and zero-padded embeddings. Zeroing outputs alone would not fix unmasked self-attention. T5 source is `google-t5/t5-base`, revision `a9723ea7f1b39c1eae772870f3b547bf6ef7e6c1`; Neodragon's text encoder is unchanged.
- The dedicated audio tokenizer matches T5TokenizerFast IDs, including normalization, added tokens and EOS handling; it uses Double scores and rejects overflow. It does not alter the video tokenizer.
- The sampler uses checkpoint-compatible ping-pong updates rather than the sample's Euler loop. It uses SplitMix64/Box–Muller seeded noise. Identical numeric seeds are not claimed equivalent to PyTorch or NumPy.
- Non-finite tensors, wrong shapes and near-silent output cause explicit failures. NaNs are never replaced with zero. Models load sequentially rather than retaining all four together.

## Measured validation

All figures below are **Mac CPU measurements**, not iPhone performance estimates or perceptual quality scores.

| Check | Measured result |
| --- | --- |
| Masked T5 vs Float32 PyTorch, five fixed scenes | Maximum absolute error `9.5367431640625e-7`; maximum case RMSE `8.574687060186441e-8` |
| Swift audio tokenizer vs pinned fast tokenizer | 55 cases passed, including Unicode, whitespace, special tokens and overflow |
| Original duration weights, 2/5/9 seconds | Maximum relative RMSE `0.0003081035`; threshold `0.005` |
| Original DiT weights, eight steps using real conditioning | Maximum absolute error `8.58306884765625e-6`; maximum relative RMSE `1.3266974910541674e-6`; threshold `0.001` |
| Original decoder weights, nine-second-conditioned latent | Relative RMSE `0.0034976509` (0.35%); threshold `0.02` |
| Production Swift runtime, 2 seconds, seed 42 | Eight steps completed; 88,200 stereo frames at 44.1 kHz, PCM16 |
| Swift generation elapsed, precompiled models | `110.836808` seconds; compilation excluded |
| Swift process sampled peak footprint | `967,700,480` bytes; 0.25-second sampling, excludes separate Core ML services |
| Host thermal state | Fair throughout the recorded run |
| Combined MP4 inspection | 48 compressed video samples unchanged; 176,400 decoded finite audio values; audio RMS `0.0964576`; duration 2.0 seconds |

Reference checks strictly load the original weights with no missing-key bypass. Selected upstream duration/decoder class definitions are used unchanged while unrelated training imports are avoided. The decoder reference computes in Float32 from the original half-precision weights. Reports and source hashes are checked into `docs/benchmarks/scene-audio-2026-11-29`.

The Mac Swift scene was “A small sailboat glides across a calm lake at sunrise.” A previously device-generated two-second video was used only to test composition. Its stored prompt omits the final period; the app's actual one-job workflow passes the exact same original prompt to both generators. No new video inference was performed in this composition test and no personal media was uploaded.

An earlier Python research candidate took `340.305` seconds including cold model initialization and conversion-library imports, with process high-water RSS `2,784,268,288` bytes. Those conditions differ from the precompiled Swift run. **No speedup is inferred from those two numbers.** Other local checks were active; these are feasibility measurements rather than isolated performance benchmarks.

## Automated tests and reproduction

The test-only audio tone and synthetic frames live exclusively in `LocalFramesTests`. They validate media composition/orchestration, not AI inference. Coverage includes original preservation, exact compressed frames, decoded non-silent sound, independent audio-model removal, partial/cancelled outcomes, missing-provider preflight, malformed requests, finite sampler output and the video-only path. UI testing opens the download consent and local license without downloading model weights.

The complete local suite passed **50 tests, 5 model-dependent tests skipped, zero failures** before the final manifest/consent additions (`build/SceneAudio/LocalTests-Runtime-1.xcresult`). All **10 audio unit tests** passed with the final bundled manifest (`LocalTests-Package-1.xcresult`). The focused download-consent/license UI test then passed with normal ad-hoc simulator signing (`LocalTests-Package-Signed-1.xcresult`). Two preceding unsigned UI runs were blocked during startup; the existing migration accesses Keychain and must run in a signed app. No production migration or safety check was bypassed. The complete Cloud result is recorded separately; simulator tests are never counted as genuine AI generation.

Research tools run locally:

```sh
python tools/scene_audio/convert_t5.py --source build/SceneAudio/t5-source --output build/SceneAudio/models/StableAudioT5MaskedFP32.mlpackage
python tools/scene_audio/export_tokenizer.py --source build/SceneAudio/t5-source --output build/SceneAudio/tokenizer-check
python tools/scene_audio/check_checkpoint.py --source /path/to/pinned/stable-audio-tools --checkpoint build/SceneAudio/official/model.safetensors --models build/SceneAudio/models --output build/SceneAudio/new-parity-report.json
swift build --package-path tools/scene_audio/Smoke --scratch-path /private/tmp/localframes-scene-audio-swift-build
```

Use the pinned dependencies in `tools/scene_audio/requirements-research.txt`; avoid overwriting previous reports. For a Swift run, extract all four verified release archives into one research directory, then run `SceneAudioSmoke prepare <extracted-directory> <new-compiled-directory>`. It compiles the packages and copies their runtime metadata/license/tokenizer. Run `SceneAudioSmoke generate <compiled-directory> <new-output.wav> 'A small sailboat glides across a calm lake at sunrise.' 2`. The harness writes timing metadata and a benchmark journal. `compose <original.mp4> <sound.wav> <new-copy.mp4>` and `inspect <original.mp4> <new-copy.mp4>` exercise the actual composer and verify unchanged picture data plus decodable sound.

`package_release.py` requires passing original-checkpoint and masked-T5 reports. Four downloadable archives carry hashes, sizes, revision, tokenizer and notices. Raw packages total **1,961,803,907 bytes** before device compilation; compiled installed size is device-specific and displayed after installation. Neither source weights nor generated media enter Git or routine Cloud tests.

## License and free infrastructure

The account owner approved the Stability AI license and contact form on November 29, 2026. The [Stability AI Community License](https://huggingface.co/stabilityai/stable-audio-open-small/blob/main/LICENSE) governs the audio weights; it is not an unrestricted Apache license. Commercial use has registration and revenue conditions. The package includes the agreement, required Notice and attribution; the app shows the agreement before installation. T5 and SentencePiece notices include Apache-2.0. The conversion repository's Apache license does not replace the weight license.

The published [scene-audio-cpu-v1 prerelease](https://github.com/AgileJurf/OfflineVideoGen/releases/tag/scene-audio-cpu-v1) distributes the optional model. All five uploaded asset digests match the local files; anonymous manifest retrieval and four HTTP 206 range requests passed. The bundled manifest pins SHA-256, exact file sizes, compatibility and component inventory. Existing Wi-Fi/resumable downloads and transactional model activation are reused. There is no audio inference backend, paid service or new Vercel dependency.

App Store Connect sign-in was restored on November 29. Before this branch's Cloud build, the existing allowance showed **25 hours total, 5 hours 21 minutes used, 19 hours 39 minutes available**. Build 51 at `3cbaa6817347696454c48c74db442ea52798a4c6` passed analysis and archiving, but failed one of 63 tests: the newer native confirmation presentation did not expose the Cancel button expected by the audio-download UI test. The other 57 tests passed and five model-dependent tests were skipped. Internal distribution did not run. The fix uses an explicit native alert cancellation action and verifies that cancellation does not start installation. The corrected focused local UI test passed in 29.447 seconds (`LocalTests-ConsentAlert-1.xcresult`). After this attempt, the team allowance showed **5 hours 30 minutes used, 19 hours 30 minutes available**. The failure is recorded in `cloud-build-51.json`. Corrected **Build 52** passed all required actions and is distributed internally; see `cloud-build-52.json`. Its consent UI test passed on the newer simulator in 26.5 seconds. Testing notes were saved, and existing Personal Device Testing membership was verified with status **Testing**. No external group was added and no App Store submission was made. The final allowance showed **5 hours 40 minutes used and 19 hours 20 minutes available**, a rounded 19-minute increase across both attempts; Build 52 displayed 10 minutes of usage. No subscription or compute purchase is authorized or needed.

## Physical iPhone acceptance checklist

1. Update to **LocalFrames 0.1.0 (52)** in TestFlight. Confirm existing videos, settings and the Neodragon model remain.
2. On Wi-Fi, install Models → Download optional audio model. Record installation time/errors and storage. Do not uninstall the app.
3. After installation, enable Airplane Mode **and switch Wi-Fi off**. Choose two seconds, seed 42, Default style, and “A small sailboat glides across a calm lake at sunrise.” Enable Generate with sound.
4. Run one complete job. Record video, audio and composition elapsed times from the journal. Confirm both the silent original and the combined copy appear, and the copy plays sound.
5. Export/play the copy in Files or Photos. Assess relevance, audible artifacts and clipping separately from the measured runtime. Sound is not guaranteed to match visible event timing.
6. Cancel a subsequent job during its audio stage. Confirm its already-completed silent video remains and the UI reports an incomplete audio job. Confirm video-only generation still works with the toggle off.
7. Remove only the optional audio model. Confirm videos and the core video model remain, and sound generation becomes unavailable until reinstallation.
8. Return benchmark files, the combined clip and the exact error/stage if any. Only then attempt longer audiovisual jobs independently.

**Pending:** actual iPhone audio installation/inference, repeated generation, perceptual review, Airplane Mode audiovisual test, physical memory/thermal acceptance, and five-/nine-second audio jobs. This Mac cannot attach Instruments to the phone's newer OS, so GPU/ANE utilization is unavailable. The user has the phone and confirmed Mirroring is unavailable; the physical checklist requires their participation.

The separately observed Build 50 nine-second video trial stopped on memory pressure at decoder frame 19/28, around 16:55 elapsed. That screen observation lacks a full memory journal/backtrace; it does not establish a cause beyond the reported pressure. This audio branch does not claim to fix that video decoder failure. Keep the first audiovisual test at two seconds.
