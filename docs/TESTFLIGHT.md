# Internal TestFlight beta

## Recorded release and regression candidate

The latest recorded release is **Local Frames 0.1.0 (53)**, source
`cb7cd9abb2e1c8bff0996c203babbb1ff538b2a3`, distributed internally on November 30,
2026. The existing **Personal Device Testing** group showed **Testing**. This
status is historical; App Store Connect access was restored on December 10.

Build 53 passed Xcode Cloud Analyze, Test and Archive with Xcode 27.2 (27B52):
61 tests passed, five model-fixture tests were skipped, zero failed.
[Recorded build results](benchmarks/neodragon-decoder-2026-11-30/cloud-build-53.json).
These were simulator tests, not successful physical-iPhone generation.

The December 10 regression branch is `codex/regression-2026-12-10`. Its next build
is a candidate until Cloud checks and internal distribution are confirmed.
[Current QA results and blockers](QA-2026-12-10.md). Do not uninstall the existing
app or remove working models to test an update.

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

1. Update the existing installation when the new internal build is announced.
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
7. Separately check cancellation, background/foreground return, keyboard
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
