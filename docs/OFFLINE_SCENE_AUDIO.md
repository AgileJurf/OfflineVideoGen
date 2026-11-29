# One-prompt offline audio and video

Development branch: `codex/offline-scene-audio`, based on the Build 50 release checkpoint (`416c275`, app source `7c5089c`). Updated November 29, 2026.

## Status

The sequential job and media composition infrastructure is implemented. **A production audio model is not registered, downloaded, or validated. This is not a sound-enabled TestFlight release.** The sound toggle is capability-gated and remains absent in the shipping configuration. Existing video-only generation remains the default.

The proposed first capability is text-conditioned scene sound and ambience, using the original scene prompt. It is not video-conditioned sound, synchronized dialogue, lip sync, narration, or guaranteed event timing. No prompt, video, or sound is sent to a service for inference.

## Job behavior

1. Snapshot the original prompt, supported video duration, and seed. Validate the installed audio model and its tokenizer before expensive video inference. A missing audio model must fail the combined request rather than silently running video-only.
2. Run the existing video engine, with its current model weights, sampling schedule, memory protection, thermal control, and cancellation behavior.
3. Save the silent original and metadata to Library before audio starts. The video engine's function-local runners return before audio model loading.
4. Generate sound with an optional `SceneAudioProviding` implementation. Its runtime must be entirely local. There is no default tone, canned sound, speech, or network fallback.
5. Encode the soundtrack to AAC and compose a new MP4 using compressed-video passthrough. Audio is trimmed to the actual video duration, without looping or stretching. The original remains unchanged.
6. Save a second library item linked to the original, including the original audio prompt, seed, audio model revision, format, sampler, measured audio duration, and composition time. Existing generation metrics continue describing the video engine only.

Audio failure or cancellation after the original is saved produces a **partial** job result. It preserves the silent video and its requested audio settings; it does not report a successful audiovisual generation. Temporary sound/composition files are removed only within the job's own temporary paths. An interruption after the original save likewise leaves that original available. Automatic restart/retry of the audio stage is not yet implemented.

Progress describes the active stage. The original video's ETA is suppressed for a combined job because it does not measure audio work. No total time estimate for audio/video is invented.

## Candidate and conversion audit

Candidate: [Stable Audio Open Small](https://huggingface.co/stabilityai/stable-audio-open-small). The official card describes T5-base conditioning, an audio diffusion transformer, a waveform autoencoder, and up to eleven seconds of stereo 44.1 kHz output. Its documented example uses eight steps, guidance 1.0, and the ping-pong sampler. English environmental sound is a better initial target than vocals. These are upstream capabilities, not measured iPhone results.

The [CoreML-Models conversion](https://github.com/john-rocky/CoreML-Models/blob/0490c7b03934dd9cae7b54c07e6a956e88e76e29/conversion_scripts/convert_stable_audio.py) and [sample app](https://github.com/john-rocky/CoreML-Models/blob/0490c7b03934dd9cae7b54c07e6a956e88e76e29/sample_apps/StableAudioDemo/StableAudioDemo/MusicGenerator.swift) were inspected at commit `0490c7b03934dd9cae7b54c07e6a956e88e76e29`. Release: `stable-audio-v1`.

Issues to resolve before adopting that conversion:

- The T5 conversion omits the attention mask that the official conditioner supplies. Zeroing padded outputs afterward does not restore masked attention inside the encoder.
- The sample uses approximate lowercase/greedy token matching and silently shortens long prompts. Local Frames requires tokenizer parity and explicit length validation.
- The sample uses Euler updates; the upstream distilled model's example specifies ping-pong. The exact checkpoint objective, denoiser wrapper, time schedule, and decoder scaling need reference validation, not guesses based on a tensor named `velocity`.
- The release notes report non-finite values in some compressed/half-precision paths. The sample replaces them with zero. Local Frames must reject invalid tensors and compare a numerically sound conversion instead of hiding NaNs.
- The sample retains all four models simultaneously. The planned runtime will load components sequentially and measure peak memory on device.

The published release archives have SHA-256 digests, but no release artifact has yet been approved as a Local Frames model package. A T5-base encoder must be validated independently; Neodragon's T5 weights are not interchangeable just because both use T5-related tokenizers.

## Access and license

The account owner explicitly approved the Stability AI license, submission of the required contact information, and the United States country selection. The form was submitted on November 29, 2026; Hugging Face displayed “You have been granted access to this model.” Marketing consent was declined. Contact details are not stored in this repository.

The official checkpoint download could not be completed through Chrome: the large-file navigation showed `ERR_BLOCKED_BY_CLIENT`, and the documented download tool timed out on a small configuration file. No browser protection was disabled. The official configuration was read through the authorized repository UI at revision `ea2772170fc06f80dfd02bea6e57a44d9d4bc9d3`. It specifies `rf_denoiser`, T5-base with 64 tokens, a 16-block/8-head/1024-width DiT, 64 latent channels, 256 latent positions, 524288 waveform samples, and duration conditioning normalized over 0–256 seconds.

The public Core ML release's FP32 DiT, duration embedder, and decoder archives were downloaded to the ignored research directory and verified against their published SHA-256 digests. The unmasked INT8 T5 artifact is excluded from the candidate. Public `google-t5/t5-base` source revision `a9723ea7f1b39c1eae772870f3b547bf6ef7e6c1` is being used for a separate masked FP32 conversion. These downloads are not a production installation or an inference validation. Full parity against the original gated audio checkpoint is still required.

The [Stability AI Community License](https://huggingface.co/stabilityai/stable-audio-open-small/blob/main/LICENSE) is not an unrestricted Apache license. It permits personal evaluation under its terms; commercial use has registration and revenue conditions. Distribution requires the agreement, attribution, and “Powered by Stability AI” identification. The conversion repository's Apache license applies to its code, not to the converted model weights. License notices and the exact model revision must accompany any eventual downloadable package. No paid account, GPU, credits, or service has been provisioned.

## Validation gates

- Upstream access is approved. Obtain the official checkpoint through a supported download path, and pin all source files and the license before distribution.
- Compare exact tokenizer IDs, masked text embeddings, duration conditioning, denoiser outputs, sampler updates, and decoded waveforms against the reference implementation.
- Reject non-finite output; measure native Core ML memory, loading, and inference time on the Mac. Mac results are not iPhone performance results.
- Package only passing components with hashes, resumable downloads, isolated installation/removal, and optional download confirmation. Do not bundle large weights into the app.
- Run a short genuine sound generation on iPhone first, then one complete two-second audio/video job with matching prompt and seed. Confirm waveform playback, both library copies, export, cancellation, and Airplane Mode with Wi-Fi off.
- Validate five seconds and then nine seconds independently. Nine-second video currently has a decoder memory-pressure failure and cannot be treated as a validated audiovisual duration.
- Enable the production provider and distribute an internal TestFlight trial only after these gates. Do not merge the development branch without approval.

## Automated testing

`SceneAudioTests` uses a clearly identified test-only tone and synthetic video frames. It tests media composition and orchestration, **not AI inference**. It checks compressed video-sample preservation, decoded non-silent audio, track count and duration, original preservation, partial/cancelled outcomes, preflight rejection, and the video-only path. The fixture provider is defined exclusively in the test target.

Local Xcode 16.4 / iOS 18.6 simulator validation completed on November 29, 2026: **47 passed, 5 model-dependent tests skipped, zero failures** (52 total). All six new scene-audio tests passed. Result bundle: ignored `build/SceneAudio/LocalTests-3.xcresult`; log: `build/SceneAudio/local-tests-3.log`. The first build overlapped a validation-method edit and failed compilation; the second run exposed a zero-sample AVFoundation timing marker in the test reader. The reader now ignores only zero-sample markers and still verifies all 48 encoded pictures and the decoded soundtrack. No new Xcode Cloud build or compute allowance was consumed for this work so far.

The research tools in `tools/scene_audio` run locally and never register a production audio provider. `convert_t5.py` checks the source weight hash, supplies the official attention mask, and compares Core ML embeddings against PyTorch. `smoke_coreml.py` requires that passing report, executes an eight-step ping-pong candidate with an explicitly identified NumPy RNG, rejects non-finite tensors, and writes a separate WAV and measurement report. Its output requires listening review and checkpoint parity; it is not an iPhone success claim.

Masked T5 conversion passed five fixed English scene prompts on the Intel Mac CPU. Maximum absolute embedding error against Float32 PyTorch: `9.5367431640625e-7`; maximum RMSE across the five cases: `8.574687060186441e-8`. The resulting Float32 package is `438,851,252` bytes. These measurements validate only this text encoder and its padding behavior, not the audio transformer, sound quality, or iPhone memory/performance. Detailed reports are under ignored `build/SceneAudio/models/StableAudioT5MaskedFP32.parity.json` and `build/SceneAudio/t5-parity-summary.json`.

`tools/scene_audio/source-lock.json` pins the downloaded artifact hashes and source revisions. Its provenance limitation is deliberate: the release tag does not contain the audited conversion script, so the public artifacts cannot substitute for full original-checkpoint parity. `requirements-research.txt` records the local Python environment. All model files remain outside Git under ignored `build/SceneAudio`; the temporary conversion environment resides in `/private/tmp/localframes-scene-audio-20261129`.

The first genuine Mac CPU candidate completed all eight diffusion predictions and decoded a finite, non-silent waveform. The saved file contains exactly 88,200 stereo frames at 44.1 kHz: two seconds, 16-bit PCM. Runtime from first model initialization through saving: `340.305` seconds; process high-water RSS: `2,784,268,288` bytes. Model initialization includes cold Core ML compilation/loading, and this Python process also imports conversion libraries. These figures do not estimate iPhone performance or a combined video/audio job. The pre-normalization waveform peak was `0.497802734375`, RMS `0.033618657904`; peak normalization was applied after trimming. There is no NaN replacement, canned sound, or network inference.

Artifact: ignored `build/SceneAudio/sailboat-sound-candidate.wav`; full prompt, seed, RNG, stage times and memory readings: `build/SceneAudio/sailboat-sound-candidate.json`. Status remains **waveform produced, awaiting listening review and full reference parity**. A valid WAV alone does not demonstrate prompt adherence or acceptable audio quality. No iPhone audio trial or new TestFlight distribution has occurred.

The official checkpoint's visible SHA-256 is `0ee8b9edbe3104cb079dd163b62589d67d9c321ea8942cbbd81e6f7d3f390be2`. Standard Hugging Face CLI authentication is not configured on this Mac. The remaining source-validation blocker is obtaining that approved 1.68 GB `model.safetensors` file through a supported download path; no credentials were created, extracted from Chrome, or printed.

## Nine-second observation during development

At the user's request, the connected iPhone was observed through iPhone Mirroring. The screen initially showed decoding 2/28 at 16:04 elapsed. On returning to Local Frames, its alert and retained job log showed a memory-pressure stop at decoding 19/28, at 16:55 elapsed. This is a screen observation, not a full benchmark journal analysis. No sampled memory peak or causal attribution to another app is available from that observation. No replacement build was installed, and the trial was not restarted.
