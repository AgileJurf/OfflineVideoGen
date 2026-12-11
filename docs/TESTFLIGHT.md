# Internal TestFlight beta

## Recorded release

The latest confirmed release is **Local Frames 0.1.0 (59)**, source
`f879b7b48d331111c38100f3820b7b757c08456c`, distributed internally December 11,
2026. **Personal Device Testing** shows **Testing**; What to Test notes are saved.
Xcode Cloud Analyze, Test, Archive and internal distribution passed using
Xcode 27.2 (27B52): **87 passed, eight optional model tests skipped, zero failed**,
including all 11 UI tests. [Release evidence](benchmarks/regression-build55/cloud-regression-59.json).

The separate real-model Cloud 57 test completed a genuine nine-second video with
generated stereo audio. It validates host execution and media integrity, not
physical-iPhone performance or offline-radio acceptance. See the
[measured result](QA-CLOUD57-REAL-AV.md) and [complete QA report](QA-BUILD55.md).
The working weights and library are retained; no model re-download is required
for this app update. Do not uninstall the app or remove working models.

## Current engine and workflow

The retained engine is Qualcomm AI Research **Neodragon** (sometimes referred to
as Snapdragon), with genuine local SSD-1B image conditioning, Pyramid MMDiT
motion diffusion and causal decoding. Native output is **512 × 320, 16:10,
24 FPS**. MOVD and the online smoothing/assistant workflow are retired.
No model selection, online sign-in or clip upload is needed for generation.

The app reuses installed weights. Only a missing installation needs the explicit
Models download: eight pinned archives total 7,881,071,452 bytes, with
32,212,254,720 bytes of free space required during setup. The optional attention
package and optional scene-audio package are separate, confirmed downloads.
Routine Cloud/simulator tests never download these weights.

Two-second physical-device generation and a five-second attention run were
previously demonstrated. Six to nine seconds remain device trials. The user
reported a nine-second Build 53 failure before audio; its journal was unavailable.
Do not interpret the duration selector as proof that every duration is reliable.

## Fresh physical-device acceptance

1. Update the existing installation to **0.1.0 (59)** in TestFlight when the phone is available.
   Confirm that models, previous clips, styles and settings remain present.
2. For offline testing, enable Airplane Mode and explicitly disable **Wi-Fi and
   Bluetooth**. Keep those settings unchanged throughout generation.
3. Use Default style, seed **42**, **2 seconds**, sound **off**, and
   “A small sailboat glides across a calm lake at sunrise.” Note whether the
   attention trial is enabled. Keep the phone foregrounded for the first run.
4. Check real motion, prompt relevance and playback. Export video, metadata and
   **Settings → Frame Lab → Export Benchmark Files**. Files appear under
   **On My iPhone → Local Frames → Videos / Benchmarks**. Reopen the app and clip.
5. Repeat the two-second run, then test five and nine seconds separately using
   the same prompt, seed and attention setting. On failure retain the journal and
   report the exact last stage, error and build. Do not remove safety protections.
6. After video-only checks pass, run a separate **two-second** test with
   **Generate with sound** enabled and the audio component installed. Verify the
   silent original and combined copy both remain. Audio is prompt-conditioned
   ambience/effects, not video-conditioned synchronization or dialogue.
7. After the shorter sound job passes, run nine seconds with sound and keep both
   movies and the journal. This remains a physical-device acceptance trial.
8. Separately check cancellation, background/foreground return, keyboard
   dismissal, playback/export and Light/Dark appearance. A force-quit does not
   promise to resume unfinished diffusion.

Simulator synthetic media tests validate file handling, orchestration and UI,
not AI output quality. Image-to-video, continuation, alternate native ratios,
trained style adapters and model-specific quality presets are not implemented.

## Distribution boundaries

Reuse **LOCAL FRAMES — Liquid Glass Development**, the LocalFrames scheme,
`com.agilejurf.localframes`, developer team `35TTQQ785M` and the existing app
record. Manually build the regression branch after verifying remaining included
Cloud hours. Analyze, test one compatible iPhone simulator, archive and distribute
to the existing internal group only. No paid compute purchase, external beta,
public App Store submission or production merge is authorized.

The Intel Mac's Xcode 16.4 tests exercise iOS 18 fallback UI. Native Liquid Glass
and current-SDK validation require the existing Cloud environment. Physical
memory, thermal, battery and offline generation acceptance require the iPhone.

Historical Build 41/MOVD/online-helper instructions remain in Git history and
historical reports; they do not describe the current application.
