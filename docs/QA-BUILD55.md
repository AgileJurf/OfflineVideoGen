# Local Frames Build 59 — reliability regression

Completed December 11, 2026. Branch: `codex/reliability-build55`.
Released **0.1.0 (59)** internally from `f879b7b48d331111c38100f3820b7b757c08456c`.
The source build setting remains 55; Xcode Cloud assigns distribution numbers.
Previous release: 0.1.0 (54), `a489c384f222d8881824bb9c65c109a980ef707f`.

**Final assessment:** required Cloud validation and internal distribution passed:
**87 tests passed, eight optional model tests skipped, zero failed**, including
all 11 UI tests. Analyze and Archive passed. The separate Cloud 57 real-model
trial completed a genuine nine-second video with generated audio. Physical
nine-second inference, hardware performance and the full quality matrix remain
unvalidated; the user reserved the phone for another job. No Mirroring was used.

## Scope and environment

- Intel Mac, Xcode 16.4 / iOS 18.5 SDK: native component tests and signed arm64
  iPhoneOS compilation. No local simulator was launched.
- iPhone 17 Pro Max, iOS 27.3 beta: USB fixture tests, read-only journal recovery
  and a short real-model attempt. No iPhone Mirroring was used. The user then
  reserved the phone for another job; further physical tests are deferred.
- Cloud: Xcode 27.2 (27B52), iPhone 17 Pro Max / iOS 27.2 simulator. This validates
  native Liquid Glass compilation; its performance is not phone performance.
- Retained engine: Qualcomm AI Research **Neodragon**, called Snapdragon by the
  user; base checkpoint and optional head8 attention. Native 512 × 320, 24 FPS.
  Longer durations remain trials. Optional Stable Audio Open Small produces
  prompt-conditioned stereo scene audio, not synchronized dialogue.
- No weights, sampler, precision, memory-warning thresholds or thermal protections
  changed. MOVD and retired online helpers were not restored. Unsupported image
  conditioning, continuation, native shapes and trained adapters stay unavailable.

## Confirmed defects and fixes

| Finding | Correction | Validation |
| --- | --- | --- |
| Memory cancellation lost stage/category | Preserve specific failure and last stage | Mac checks and seven physical diagnostic tests pass |
| Partial audio error omitted from Frame Lab | Retain audio failure | Same diagnostic tests pass |
| Generic error replaced failing partition | Preserve specific model error | Same diagnostic tests pass |
| Malformed oversized journal hid healthy files | Isolate unreadable journals | Same diagnostic tests pass |
| Truncated soundtrack passed header-only validation | Decode stereo PCM and check full coverage, finite samples and timing | Negative fixtures and real-output positive controls pass; physical media tests pass |
| Debug USB launch could not locate embedded package framework | Add inherited and @executable_path/Frameworks runtime paths | Original dyld failure retained; corrected phone launch and seven tests pass |
| Debug UI fixtures reset shared preferences | UUID-specific defaults suite and isolated fixture tab state | Cloud 59 persistence/isolation test passed |
| Offline help incorrectly denied AI audio support | Describe optional offline scene-audio trial and limits | Cloud 59 navigation test passed |
| UI helper could not identify Generate as visible | Check the fixed button against the actual tab-bar edge | Cloud 59 repeated cold launch passed |
| Interrupted cleanup rejected missing marker/parent paths | Lexical path components with traversal/symlink rejection retained | Reproduced on phone; Cloud 58/59 migration tests passed; final phone retest deferred |
| Unsafe pending cleanup was overwritten by later deletion | Persist incomplete state and stop before later file/credential removal | Eight checks failed before; native and Cloud 58/59 regression passed |

The deletion inventory is unchanged. Tests use owned disposable fixtures and cover
missing parents, traversal, existing/dangling symlinks, durable pending state,
blocked/resolved retries and exactly-once accounting. See
[migration evidence](benchmarks/regression-build55/migration-regression.json).

Audio validation initially rejected a valid AAC file with a 1.952109-second track
header but all 88,200 decoded stereo frames. This was corrected before release:
acceptance uses decoded coverage rather than container duration alone.

## Executed regression

| Run | Result | Limits |
| --- | --- | --- |
| Build 54-source diagnostic/media reproduction | Five checks failed | Establishes original defects |
| Fixed native Mac diagnostic/media checks | Seven passed | Includes real silent/audio output positive controls, not new phone generation |
| Corrected USB diagnostic suite | Seven passed, zero failed | Physical fixture/journal tests |
| Broader USB suite before final migration fixes | 73 passed, six opt-in model tests skipped, one failed; 80 cases | Four failed assertions in migration case; all 12 media and 11 audio orchestration tests passed |
| Focused USB migration reproduction | Failed missing-parent recovery | Existing /private/var root normalized differently from missing candidate |
| Native pending-cleanup before/after | Eight failed checks before; zero after, two scenarios | Includes outside/later file preservation and recovery |
| USB UI runner | Blocked before execution | Sharing authentication error 12 / response timeout |
| Final signed iPhoneOS compilation | Passed | Local SDK validates fallback UI, not iOS 26+ APIs |
| Cloud 58 unit/UI/analyze/archive | 84 passed, eight skipped, three UI assertions failed; analysis/archive passed | All 19 migration tests passed; internal distribution blocked |
| Cloud 59 corrected regression | 87 passed, eight skipped, zero failed; analyze/archive/internal distribution passed | All 11 UI cases and 19 migration/style/storage cases passed |

A first USB UI invocation contained a mistyped selector; its corrected retry hit
the same runner authentication failure. Neither counts as a UI pass. A sandboxed
AVFoundation attempt was blocked by media-service access; its authorized rerun
passed. A native harness invocation without required arguments was corrected;
this was not an application defect.

## Real nine-second audiovisual Cloud trial

The opt-in LocalFramesRealModel scheme uses production installers, verified
weights, video/audio engines, composition, library and Files export. Request:
Sailboat, seed 42, Default, nine seconds, 512 × 320, 24 FPS, head8 and scene audio.
It does not substitute fixture inference. Ordinary tests do not download models.

| Cloud build | Revision | Outcome |
| --- | --- | --- |
| 55 | ac3f00a | Compilation failed: optimized SwiftPM VideoEngine lacked -enable-testing; no inference |
| 56 | 693e819 | Compile passed (30.4 s); installation passed (557.316 s); 30-minute test timeout during motion unit 24/27; no decoded video/audio |
| 57 | 00fad56 | Passed both cases: installation 8m 16.8s; uninterrupted generation/media validation 28m 36.1s |

Package testability is enabled only for the named real-model workflow; ordinary
builds and Release archives keep their flags. Cloud 56's command imposed a
1,800-second maximum, overriding the earlier plan's 5,400-second request.
Apple's [test-plan documentation](https://developer.apple.com/documentation/xcode/organizing-tests-to-improve-feedback)
explains that the maximum still applies when a test requests more time. This is
an observed command limit, not an assumed universal Cloud policy.

Cloud 56 completed 190 compile operations (168 base, 18 attention replacements,
four audio components) and 23 motion units. No memory-warning cancellation or
unsupported Core ML operation was observed before timeout. Decoding and audio
never started; no complete-generation, speed or quality gain is claimed.

Cloud 57 separates verified installation from one uninterrupted production AV
job, each capped at 1,800 seconds. A matching installation receipt is mandatory.
Inference, acceptance checks and no-retry policy are unchanged. Bounded periodic
journal attachments preserve evidence on timeout. This run completed successfully
within the observed cap, with 83.926 seconds remaining in the generation case. Evidence:
[55](benchmarks/regression-build55/cloud-real-model-55.json),
[56](benchmarks/regression-build55/cloud-real-model-56.json),
[57](benchmarks/regression-build55/cloud-real-model-57.json).

The completed output has 216 distinct exported frames at 512 × 320 / 24 FPS
and 396,900 stereo sample frames at 44.1 kHz. Video engine: 1,690.846 s;
audio synthesis: 23.166 s; sampled app-process peak: 1,932,178,048 bytes.
These are Cloud CPU-only request measurements, excluding separate Core ML services.
No inference engine code changed between successful Cloud 57 and release 59.
See [detailed measured report](QA-CLOUD57-REAL-AV.md). Original and combined movie
payloads were preserved. Three sampled frames show later blur/banding and reflection
distortion; no visual-quality improvement or subjective soundtrack approval is claimed.

For generation-success accounting, two Cloud trials actually started inference:
Build 56 timed out and Build 57 completed (one completion out of two starts).
Their installation/test-budget boundaries differ, so this is not a controlled
performance comparison. The final staged setup has one successful AV sample out
of one attempt; repeated-generation reliability is not established by that sample.
Build 55 failed before inference and is not counted as a generation attempt.

## Physical-device evidence

USB recovered three historical **Build 52** nine-second memory cancellations,
not the lost Build 53 journal. Two show the old video-decoder growth already
targeted by Build 53; another failed in the separate first-image VAE. See
[recovered evidence](QA-RECOVERED-PHONE.md). These do not establish a current
regression or validate the decoder fix on the phone.

A current two-second AV attempt entered real first-image inference, then was
backgrounded at 9.687 s and paused safely at 9.694 s. At the final captured
580.526 s snapshot it remained paused, nominal and at 68,011,896-byte footprint.
Only this test was interrupted after the user reserved the phone for another
job. No completed video or audio was reached. This is incomplete acceptance,
not a demonstrated inference failure. Airplane Mode was not verified. See
[partial-device evidence](benchmarks/regression-build55/device-partial-av.json).

A private safety copy preserves seven videos, thumbnails and metadata, creation
preferences, styles and export history: 24 files before the index, 1,819,353 bytes.
An absent defaults plist was not invented or overwritten. Installed weights were
read without re-downloading. Raw journals/backups stay in ignored build/QA-Build55
and are not published in Git.

## Remaining acceptance gates

- Full temporal playback review and subjective soundtrack relevance/quality review
  remain beyond the completed structural media checks and three-frame inspection.
- Complete physical nine-second AV, repeated jobs, cancellation, playback/export
  and offline tests when the phone is available again.
- Device checklist: install components; enable Airplane Mode and explicitly turn
  Wi-Fi and Bluetooth off; run fixed-prompt two-second silent, two-second sound,
  then nine-second sound jobs. Keep originals and export benchmark files. Report
  the precise last stage/error for a failure.
- The full real-model style/prompt quality matrix, physical Photos permission/export,
  VoiceOver/Dynamic Type and interrupted/repeated inference remain incomplete.
  Automated custom-style and generation-preference persistence checks passed.
- GPU/ANE placement, battery impact and complete current-device performance are
  unmeasured. CPU/footprint/thermal journals do not measure GPU utilization.
  No model-quality or speed improvement is claimed.

## Release and compute usage

Source build is 55; Cloud assigns increasing build numbers. Builds 55–57 are
test-only, not TestFlight releases. The ordinary manual Liquid Glass Development
workflow retains clean analysis, unit/UI tests, internal-only archive and Personal
Device Testing distribution. No production merge, external distribution or public
App Store submission occurred.

Final observed allowance: **1h 57m used / 23h 3m available** of the included
25h, resetting January 3. Compared with the 11-minute pre-trial observation, account
usage increased by 106 minutes across these runs; the dashboard is account-wide
and can include concurrent work. No paid allowance or service was purchased.

Raw evidence includes BeforeEvidence, AfterUnsandboxedEvidence,
DeviceDiagnosticsRunpathFix.xcresult, device-unit-regression.log,
MigrationDiagnosis.xcresult, MigrationNativeCheck/{before,after,validation}.json
and downloaded Cloud bundles under ignored build/QA-Build55.

Build **58** was started manually on the existing internal workflow for revision
`27111cede3ffced673417749be19a4aacb390d4a`. Source identity was confirmed in
App Store Connect. It includes final cleanup fixes and expanded UI/unit coverage;
it does not download production models. [Run record](benchmarks/regression-build55/cloud-regression-58.json).

Build 58 analysis/archive passed, but its three UI assertion failures prevented
internal distribution. It was not released.

## Cloud 58 UI failure diagnosis and corrective rerun

All 76 executed unit/integration tests passed, including 19 StudioTests and the
cleanup recovery cases. Eight optional model tests were skipped. Eight of eleven
UI cases passed. The three failures were confirmed incorrect test assumptions:

- The native Appearance picker selected Dark and exposed `Appearance, Dark` as
  its accessibility label, with no value. Duration similarly exposed `Duration,
  5 seconds`. Exact selected-label assertions replace incorrect value checks;
  all relaunch and independent-fixture persistence checks remain.
- Generate ended at y=865; tab-bar top was y=873. A downloaded test-recording
  frame confirms a fully visible button with an eight-point gap. The test had
  required twelve points and repeatedly swiped a fixed control. A dedicated
  check now verifies presence, hittability, full-window containment, original top
  boundary and no tab-bar overlap. Disabled-state and scroll-row checks remain.

No production UI was changed to accommodate these test corrections. The final
UI-test source passed arm64 iPhoneOS typechecking, then all 11 UI cases passed in
Cloud 59. Build 58 was not released despite its successful signed archive.

## Final release record and modified source

[Cloud 59 evidence](benchmarks/regression-build55/cloud-regression-59.json) records
all test groups, the downloaded runtime-log hash, source revision, signing/archive
success and TestFlight build ID. **Personal Device Testing** displayed
**0.1.0 (59), Testing**, with one internal tester. What to Test notes were saved
and verified after reloading. The phone was not foregrounded, reinstalled or
operated after the user reserved it for the other job. No production branch merge
or external/public release was performed.

Production changes are limited to diagnostic handling (AppModel, BenchmarkSummary,
JobActivityLog, BenchmarkLog and BenchmarkView), save/audio validation boundaries
(SceneGenerationJob and VideoMediaValidation), cleanup recovery (LegacyMigration),
DEBUG preference isolation (LocalFramesApp, RootView and StudioDesign), offline
help (SettingsView) and standard app framework search paths (project.pbxproj).
Tests, the opt-in Cloud scheme/plan, conditional package testability and post-clone
workflow routing changed as documented. No weights or inference architecture changed.

The original working source is recoverable from the Build 54 commit above;
subsequent commits preserve each correction. User media backups and generated
Cloud MP4 samples remain local and ignored by Git. No existing installer command
files were present to update; installation uses the existing TestFlight app.
